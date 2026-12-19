# frozen_string_literal: true

# app/services/ai/run_service.rb
module Ai
  class RunService
    class << self
      def list(params = {})
        scope = Ai::Run.includes(:profile, :user, :chat_message)
        scope = scope.where(feature: params[:feature]) if params[:feature].present? && params[:feature] != AiConstants::Filter::ALL
        scope = scope.where(status: params[:status]) if params[:status].present? && params[:status] != AiConstants::Filter::ALL
        scope = scope.where(provider: params[:provider]) if params[:provider].present? && params[:provider] != AiConstants::Filter::ALL
        scope = scope.where(model: params[:model]) if params[:model].present? && params[:model] != AiConstants::Filter::ALL
        scope = scope.where(ai_profile_id: params[:profile_id]) if params[:profile_id].present?
        scope = scope.where(user_id: params[:user_id]) if params[:user_id].present?
        if params[:search].present?
          scope = scope.left_joins(:profile).where(
            "ai_runs.model ILIKE :q OR ai_runs.feature ILIKE :q OR ai_runs.provider ILIKE :q OR ai_profiles.key ILIKE :q",
            q: "%#{params[:search]}%"
          )
        end
        scope
      end

      def find(id)
        Ai::Run.includes(:profile, :user, :chat_message).find(id)
      end

      def execute_chat(user:, feature:, profile_key:, messages:, chat_message: nil, prompt_values: {}, metadata: {})
        profile = Ai::ProfileService.resolve!(profile_key)
        prepared_messages = with_system_prompt(profile, messages, prompt_values)
        llm_messages = Ai::ToonService.prepare_messages_for_llm(prepared_messages)
        run = create_run!(user, profile, feature, llm_messages, chat_message, metadata)
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        result = invoke_chat_with_recovery(
          profile: profile,
          run: run,
          messages: llm_messages,
          temperature: profile.temperature.to_f,
          max_tokens: profile.max_output_tokens,
          timeout_seconds: profile.timeout_seconds
        )

        latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
        choice = result.dig(AiConstants::ResponseKeys::CHOICES, 0) || {}
        message_obj = choice[AiConstants::ResponseKeys::MESSAGE] || {}
        output = message_obj[AiConstants::ResponseKeys::CONTENT].to_s

        if result[:error].present?
          fail_run!(run, result[:error], latency_ms, result)
        elsif output.blank?
          finish_reason = choice[AiConstants::ResponseKeys::FINISH_REASON]
          error_msg = if finish_reason == AiConstants::ResponseKeys::LENGTH
            "AI provider token limit exceeded during generation (finish_reason: length)"
          else
            ::MessageService::Ai.t(::MessageService::Ai::NO_RESPONSE)
          end
          fail_run!(run, error_msg, latency_ms, result)
          result[:error] = error_msg
        else
          converted_output = Ai::ToonService.toon_to_json(output)
          message_obj[AiConstants::ResponseKeys::CONTENT] = converted_output
          complete_run!(run, result, latency_ms)
        end
        result
      rescue StandardError => error
        latency_ms = started_at ? ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round : nil
        fail_run!(run, error.message, latency_ms) if run
        raise
      end

      def execute_summarize(user:, text:, profile_key: nil, locale: nil, timezone: nil, user_notes: nil, contacts: [], atom: nil, metadata: {})
        profile = Ai::ProfileService.resolve!(profile_key.presence || AiConstants::ProfileKey::SUMMARIZE)
        language = LocaleService.language_name(locale)
        clean_text = text.to_s.strip
        clean_notes = user_notes.to_s.strip.presence
        clean_contacts = Array(contacts).filter_map { |name| name.to_s.strip.presence }.uniq
        max_chars = [ SettingService.get(SettingConstants::Keys::AI_SUMMARY_CHUNK_MAX_CHARS).to_i, 1_000 ].max

        if clean_text.length <= max_chars
          return summarize_single_pass(
            user: user,
            profile: profile,
            text: clean_text,
            language: language,
            timezone: timezone,
            user_notes: clean_notes,
            contacts: clean_contacts,
            metadata: metadata
          )
        end

        summarize_map_reduce(
          user: user,
          profile: profile,
          text: clean_text,
          language: language,
          timezone: timezone,
          max_chars: max_chars,
          user_notes: clean_notes,
          contacts: clean_contacts,
          atom: atom,
          metadata: metadata
        )
      end

      def execute_prompt(user:, feature:, system_prompt:, user_content:, profile_key: nil, metadata: {})
        profile = Ai::ProfileService.resolve!(profile_key.presence || AiConstants::ProfileKey::SUMMARIZE)
        messages = [
          { role: AiConstants::ChatRole::SYSTEM, content: system_prompt },
          { role: AiConstants::ChatRole::USER, content: user_content.to_s }
        ]

        run_chat_completion(
          user: user,
          profile: profile,
          feature: feature,
          messages: messages,
          metadata: metadata
        )
      end

      def start_transcribe(user:, provider:, model:, metadata: {})
        Ai::Run.create!(
          user: user,
          profile: nil,
          feature: AiConstants::RunFeature::TRANSCRIBE,
          provider: provider,
          model: model,
          status: AiConstants::RunStatus::PROCESSING,
          metadata: metadata
        )
      end

      def finish_transcribe(run, audio_seconds: nil, transcript_chars: nil, latency_ms: nil, error: nil, usage: nil, model: nil)
        run.model = model.to_s.strip if model.present?
        normalized = extract_usage(usage)
        run.metadata.audio_seconds = audio_seconds.round(2) if audio_seconds.present?
        run.metadata.cached_tokens = normalized[:cached_tokens] if normalized[:cached_tokens].positive?
        cost = Ai::CostCalculator.calculate_transcription(
          provider: run.provider,
          model: run.model,
          audio_seconds: audio_seconds,
          prompt_tokens: normalized[:prompt_tokens],
          completion_tokens: normalized[:completion_tokens],
          cached_tokens: normalized[:cached_tokens]
        )

        run.update!(
          status: error.present? ? AiConstants::RunStatus::FAILED : AiConstants::RunStatus::COMPLETED,
          output_chars: transcript_chars.to_i,
          prompt_tokens: normalized[:prompt_tokens],
          completion_tokens: normalized[:completion_tokens],
          total_tokens: normalized[:total_tokens],
          latency_ms: latency_ms,
          error: error,
          cost: cost
        )

        if error.blank? && run.user.present? && (audio_seconds.to_f.positive? || cost.to_f.positive?)
          CreditsService.charge_transcription(
            user: run.user,
            audio_seconds: audio_seconds.to_f.positive? ? audio_seconds : 1.0,
            cost_usd: cost,
            metadata: { "ai_run_id" => run.id }
          )
        end

        run
      rescue StandardError => e
        Rails.logger.warn("[AI-RUNS] transcribe finalize failed: #{e.message}")
        nil
      end

      def record_direct_run!(
        user:,
        feature:,
        provider:,
        model:,
        status: AiConstants::RunStatus::COMPLETED,
        input_chars: 0,
        output_chars: 0,
        usage: nil,
        audio_seconds: nil,
        latency_ms: nil,
        error: nil,
        metadata: {}
      )
        normalized = extract_usage(usage)
        cost = calculate_direct_cost(
          feature: feature,
          provider: provider,
          model: model,
          usage: normalized,
          audio_seconds: audio_seconds,
          input_chars: input_chars
        )

        run_meta = metadata.respond_to?(:to_h) ? metadata.to_h.dup : {}
        run_meta["cached_tokens"] = normalized[:cached_tokens] if normalized[:cached_tokens].positive?
        run_meta["audio_seconds"] = audio_seconds.to_f.round(2) if audio_seconds.to_f.positive?

        run = Ai::Run.create!(
          user: user,
          profile: nil,
          feature: feature,
          provider: provider,
          model: model,
          status: status,
          input_chars: input_chars.to_i,
          output_chars: output_chars.to_i,
          prompt_tokens: normalized[:prompt_tokens],
          completion_tokens: normalized[:completion_tokens],
          total_tokens: normalized[:total_tokens],
          cost: cost,
          latency_ms: latency_ms,
          error: error,
          metadata: run_meta
        )

        charge_direct_run_credits(run, feature: feature, usage: normalized, audio_seconds: audio_seconds, input_chars: input_chars) if status == AiConstants::RunStatus::COMPLETED
        run
      rescue StandardError => e
        Rails.logger.warn("[AI-RUNS] direct run record failed (#{feature}): #{e.message}")
        nil
      end

      private

      def summarize_single_pass(user:, profile:, text:, language:, timezone: nil, system_prompt: nil, user_notes: nil, contacts: [], metadata: {})
        today_label = Ai::SummaryParser.current_local_time(timezone).to_date.strftime("%A, %Y-%m-%d")
        resolved_prompt = system_prompt || format(
          AiConstants::AiPrompt::SUMMARIZE_MARKDOWN,
          today: today_label,
          language: language
        )
        if system_prompt.nil? && user_notes.present?
          resolved_prompt = "#{resolved_prompt}\n#{AiConstants::AiPrompt::USER_NOTES_GUIDANCE}"
        end
        contact_header = if system_prompt.nil? && Array(contacts).any?
          "Verified meeting contacts: #{Array(contacts).join(', ')}\n\n"
        else
          ""
        end
        user_content = if system_prompt.nil? && user_notes.present?
          "#{contact_header}User scratchpad notes (prioritize and expand these points):\n#{user_notes}\n\nTranscript:\n#{text}"
        elsif contact_header.present?
          "#{contact_header}#{text}"
        else
          text
        end
        messages = [
          { role: AiConstants::ChatRole::SYSTEM, content: resolved_prompt },
          { role: AiConstants::ChatRole::USER, content: user_content }
        ]
        run_chat_completion(
          user: user,
          profile: profile,
          feature: AiConstants::RunFeature::SUMMARIZE,
          messages: messages,
          metadata: metadata
        )
      end

      def run_chat_completion(user:, profile:, feature:, messages:, metadata: {})
        run = create_run!(user, profile, feature, messages, nil, metadata)
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        result = invoke_chat_with_recovery(
          profile: profile,
          run: run,
          messages: messages,
          temperature: 0.5,
          max_tokens: 3_000,
          timeout_seconds: profile.timeout_seconds
        )

        latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
        output = Ai::Providers::Client.text_from(result)

        if result[:error].present?
          fail_run!(run, result[:error], latency_ms, result)
        elsif output.blank?
          error_msg = ::MessageService::Ai.t(::MessageService::Ai::NO_RESPONSE)
          fail_run!(run, error_msg, latency_ms, result)
          result[:error] = error_msg
        else
          complete_run!(run, result, latency_ms)
        end
        result
      rescue StandardError => error
        latency_ms = started_at ? ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round : nil
        fail_run!(run, error.message, latency_ms) if run
        raise
      end

      def summarize_map_reduce(user:, profile:, text:, language:, max_chars:, timezone: nil, user_notes: nil, contacts: [], atom: nil, depth: 0, metadata: {})
        chunks = split_text_for_summary(text, max_chars)
        total_chunks = chunks.size
        today = Ai::SummaryParser.current_local_time(timezone).to_date.strftime("%A, %Y-%m-%d")
        base_meta = metadata.respond_to?(:to_h) ? metadata.to_h.dup : {}
        cache = load_summary_chunk_cache(atom, depth: depth, total_chunks: total_chunks, text: text)

        partial_summaries = []
        chunks.each_with_index do |chunk, idx|
          cached_part = cache["parts"][idx.to_s]
          if cached_part.present?
            partial_summaries << cached_part
            next
          end

          chunk_prompt = format(
            AiConstants::AiPrompt::SUMMARIZE_CHUNK,
            chunk_number: idx + 1,
            total_chunks: total_chunks,
            today: today,
            language: language
          )
          chunk_result = summarize_single_pass(
            user: user,
            profile: profile,
            text: chunk,
            language: language,
            timezone: timezone,
            system_prompt: chunk_prompt,
            metadata: base_meta.merge("chunk_index" => idx, "total_chunks" => total_chunks)
          )
          return chunk_result if chunk_result[:error].present?

          part_text = Ai::Providers::Client.text_from(chunk_result)
          cache["parts"][idx.to_s] = part_text
          persist_summary_chunk_cache(atom, cache)
          partial_summaries << part_text
        end

        combined = partial_summaries.each_with_index.map do |part, idx|
          "### Section #{idx + 1}/#{total_chunks}\n#{part}"
        end.join("\n\n")

        final_result = if combined.length > max_chars
          summarize_map_reduce(
            user: user,
            profile: profile,
            text: combined,
            language: language,
            timezone: timezone,
            max_chars: max_chars,
            user_notes: user_notes,
            contacts: contacts,
            atom: atom,
            depth: depth + 1,
            metadata: base_meta
          )
        else
          summarize_single_pass(
            user: user,
            profile: profile,
            text: combined,
            language: language,
            timezone: timezone,
            user_notes: user_notes,
            contacts: contacts,
            metadata: base_meta.merge("total_chunks" => total_chunks)
          )
        end

        if depth.zero? && atom.present? && final_result[:error].blank?
          clear_summary_chunk_cache(atom)
        end

        final_result
      end

      def load_summary_chunk_cache(atom, depth:, total_chunks:, text:)
        require "digest"
        fingerprint = Digest::SHA256.hexdigest("#{depth}:#{total_chunks}:#{text.bytesize}:#{text[0, 128]}")
        existing = atom&.metadata&.summary_chunks
        if existing.is_a?(Hash) && existing["fingerprint"] == fingerprint && existing["parts"].is_a?(Hash)
          return { "fingerprint" => fingerprint, "parts" => existing["parts"].dup }
        end

        { "fingerprint" => fingerprint, "parts" => {} }
      end

      def persist_summary_chunk_cache(atom, cache)
        return if atom.nil?

        atom.metadata.summary_chunks = cache
        atom.update!(metadata: atom.metadata)
      rescue StandardError => e
        Rails.logger.warn("[AI-RUNS] chunk cache persist failed for atom #{atom.id}: #{e.message}")
      end

      def clear_summary_chunk_cache(atom)
        return if atom.nil? || atom.metadata.summary_chunks.nil?

        atom.metadata.summary_chunks = nil
        atom.update!(metadata: atom.metadata)
      rescue StandardError => e
        Rails.logger.warn("[AI-RUNS] chunk cache clear failed for atom #{atom.id}: #{e.message}")
      end

      def split_text_for_summary(text, max_chars)
        return [ text ] if text.length <= max_chars

        chunks = []
        remaining = text.dup

        until remaining.empty?
          if remaining.length <= max_chars
            chunks << remaining.strip
            break
          end

          slice = remaining[0, max_chars]
          split_at = slice.rindex("\n\n") || slice.rindex(/\n/) || slice.rindex(/[.!?]\s/) || slice.rindex(/\s/)
          split_at = max_chars if split_at.nil? || split_at < (max_chars / 2)

          part = remaining[0, split_at].strip
          chunks << part if part.present?
          remaining = remaining[split_at..].to_s.strip
        end

        chunks
      end

      def with_system_prompt(profile, messages, prompt_values)
        prompt = Ai::ProfileService.prompt_for(profile, **prompt_values)
        return messages if prompt.blank?
        return messages if messages.any? { |msg| msg[:role] == AiConstants::ChatRole::SYSTEM || msg[AiConstants::ResponseKeys::ROLE] == AiConstants::ChatRole::SYSTEM }

        [ { role: AiConstants::ChatRole::SYSTEM, content: prompt }, *messages ]
      end

      def create_run!(user, profile, feature, messages, chat_message, metadata)
        Ai::Run.create!(
          user: user,
          profile: profile,
          chat_message: chat_message,
          feature: feature,
          provider: profile.provider,
          model: profile.model,
          status: AiConstants::RunStatus::PROCESSING,
          input_messages_count: messages.size,
          input_chars: messages.sum { |msg| msg[:content].to_s.length + msg[AiConstants::ResponseKeys::CONTENT].to_s.length },
          metadata: metadata
        )
      end

      def complete_run!(run, result, latency_ms)
        normalized = extract_usage(result[AiConstants::UsageKeys::USAGE])
        choice = result.dig(AiConstants::ResponseKeys::CHOICES, 0) || {}
        message_obj = choice[AiConstants::ResponseKeys::MESSAGE] || {}
        output = message_obj[AiConstants::ResponseKeys::CONTENT].to_s

        cost = Ai::CostCalculator.calculate(
          provider: run.provider,
          model: run.model,
          prompt_tokens: normalized[:prompt_tokens],
          completion_tokens: normalized[:completion_tokens],
          cached_tokens: normalized[:cached_tokens],
          cache_creation_tokens: normalized[:cache_creation_tokens]
        )

        run.metadata.cached_tokens = normalized[:cached_tokens] if normalized[:cached_tokens].positive?
        if result.is_a?(Hash)
          run.metadata.http_status = result[:http_status] if result[:http_status].present?
          run.metadata.provider_error = result[:raw_error].to_s.truncate(500) if result[:raw_error].present?
        end
        run.update!(
          status: AiConstants::RunStatus::COMPLETED,
          output_chars: output.length,
          prompt_tokens: normalized[:prompt_tokens],
          completion_tokens: normalized[:completion_tokens],
          total_tokens: normalized[:total_tokens],
          cost: cost,
          latency_ms: latency_ms,
          error: nil
        )

        charge_completed_run_credits(run, normalized[:prompt_tokens], normalized[:completion_tokens], cost)
      end

      def fail_run!(run, error, latency_ms, result = nil)
        normalized = extract_usage(result ? result[AiConstants::UsageKeys::USAGE] : nil)

        cost = if normalized[:prompt_tokens].positive? || normalized[:completion_tokens].positive?
          Ai::CostCalculator.calculate(
            provider: run.provider,
            model: run.model,
            prompt_tokens: normalized[:prompt_tokens],
            completion_tokens: normalized[:completion_tokens],
            cached_tokens: normalized[:cached_tokens],
            cache_creation_tokens: normalized[:cache_creation_tokens]
          )
        else
          0.0
        end

        run.metadata.cached_tokens = normalized[:cached_tokens] if normalized[:cached_tokens].positive?
        if result.is_a?(Hash)
          run.metadata.http_status = result[:http_status] if result[:http_status].present?
          run.metadata.provider_error = result[:raw_error].to_s.truncate(500) if result[:raw_error].present?
        end
        run.update!(
          status: AiConstants::RunStatus::FAILED,
          output_chars: 0,
          prompt_tokens: normalized[:prompt_tokens],
          completion_tokens: normalized[:completion_tokens],
          total_tokens: normalized[:total_tokens],
          cost: cost,
          latency_ms: latency_ms,
          error: error
        )
      end

      def invoke_chat_with_recovery(profile:, run:, messages:, temperature:, max_tokens:, timeout_seconds:)
        max_attempts = (AiConstants::Provider::FALLBACK_MODELS[profile.provider]&.size || 0) + 1
        active_model = profile.model
        attempts = 0

        if Ai::ModelDeprecationService.deprecated?(profile.provider, active_model)
          replacement = Ai::ModelDeprecationService.recover!(
            profile: profile,
            failed_model: active_model,
            raw_error: "Configured model '#{active_model}' is marked deprecated"
          )
          if replacement.present? && replacement != active_model
            active_model = replacement
            run.update!(model: replacement)
          end
        end

        loop do
          attempts += 1
          result = Ai::Providers::Client.chat(
            provider: profile.provider,
            messages: messages,
            model: active_model,
            temperature: temperature,
            max_tokens: max_tokens,
            timeout_seconds: timeout_seconds
          )
          return result unless result[:deprecated_model] && attempts < max_attempts

          replacement = Ai::ModelDeprecationService.recover!(
            profile: profile,
            failed_model: active_model,
            raw_error: result[:raw_error]
          )
          return result if replacement.blank? || replacement == active_model

          active_model = replacement
          run.update!(model: replacement)
        end
      end

      def extract_usage(usage)
        empty = { prompt_tokens: 0, completion_tokens: 0, cached_tokens: 0, cache_creation_tokens: 0, total_tokens: 0 }
        return empty unless usage.is_a?(Hash)

        # Native Gemini usageMetadata format (camelCase).
        if usage.key?(AiConstants::UsageKeys::PROMPT_TOKEN_COUNT) || usage.key?(AiConstants::UsageKeys::CANDIDATES_TOKEN_COUNT)
          prompt = usage[AiConstants::UsageKeys::PROMPT_TOKEN_COUNT].to_i
          candidates = usage[AiConstants::UsageKeys::CANDIDATES_TOKEN_COUNT].to_i
          thoughts = usage[AiConstants::UsageKeys::THOUGHTS_TOKEN_COUNT].to_i
          completion = candidates + thoughts
          cached = usage[AiConstants::UsageKeys::CACHED_CONTENT_TOKEN_COUNT_CAMEL].to_i
          total = usage[AiConstants::UsageKeys::TOTAL_TOKEN_COUNT].to_i
          total = prompt + completion if total <= 0
          return { prompt_tokens: prompt, completion_tokens: completion, cached_tokens: cached, cache_creation_tokens: 0, total_tokens: total }
        end

        # Native Anthropic usage format: input_tokens excludes cache read and cache creation tokens.
        if usage.key?(AiConstants::UsageKeys::INPUT_TOKENS) && !usage.key?(AiConstants::UsageKeys::PROMPT_TOKENS)
          cache_read = usage[AiConstants::UsageKeys::CACHE_READ_INPUT_TOKENS].to_i
          cache_creation = usage[AiConstants::UsageKeys::CACHE_CREATION_INPUT_TOKENS].to_i
          prompt = usage[AiConstants::UsageKeys::INPUT_TOKENS].to_i + cache_read + cache_creation
          completion = usage[AiConstants::UsageKeys::OUTPUT_TOKENS].to_i
          return {
            prompt_tokens: prompt,
            completion_tokens: completion,
            cached_tokens: cache_read,
            cache_creation_tokens: cache_creation,
            total_tokens: prompt + completion
          }
        end

        # OpenAI-compatible format (OpenAI, DeepSeek, Gemini OpenAI-compat, OpenRouter).
        prompt = usage[AiConstants::UsageKeys::PROMPT_TOKENS].to_i
        completion = usage[AiConstants::UsageKeys::COMPLETION_TOKENS].to_i
        cached = extract_cached_tokens(usage).to_i
        cache_creation = usage[AiConstants::UsageKeys::CACHE_CREATION_INPUT_TOKENS].to_i
        reasoning = usage.dig(AiConstants::UsageKeys::COMPLETION_TOKENS_DETAILS, AiConstants::UsageKeys::REASONING_TOKENS).to_i
        reported_total = usage[AiConstants::UsageKeys::TOTAL_TOKENS].to_i

        # Only add reasoning_tokens if total_tokens confirms they were excluded from completion_tokens.
        if reasoning.positive? && reported_total == (prompt + completion + reasoning)
          completion += reasoning
        end

        total = reported_total.positive? ? reported_total : (prompt + completion)
        {
          prompt_tokens: prompt,
          completion_tokens: completion,
          cached_tokens: cached,
          cache_creation_tokens: cache_creation,
          total_tokens: total
        }
      end

      def extract_cached_tokens(usage)
        return 0 unless usage.is_a?(Hash)

        usage.dig(AiConstants::UsageKeys::PROMPT_TOKENS_DETAILS, AiConstants::UsageKeys::CACHED_TOKENS) ||
          usage[AiConstants::UsageKeys::PROMPT_CACHE_HIT_TOKENS] ||
          usage[AiConstants::UsageKeys::CACHE_READ_INPUT_TOKENS] ||
          usage.dig(AiConstants::UsageKeys::USAGE_METADATA, AiConstants::UsageKeys::CACHED_CONTENT_TOKEN_COUNT) ||
          usage[AiConstants::UsageKeys::CACHED_CONTENT_TOKEN_COUNT_CAMEL] ||
          usage[AiConstants::UsageKeys::CACHED_TOKENS] ||
          0
      end

      def calculate_direct_cost(feature:, provider:, model:, usage:, audio_seconds:, input_chars:)
        case feature.to_s
        when AiConstants::RunFeature::TTS
          Ai::CostCalculator.calculate_tts(provider: provider, characters: input_chars)
        when AiConstants::RunFeature::TRANSCRIBE, AiConstants::RunFeature::DIARIZE
          Ai::CostCalculator.calculate_transcription(
            provider: provider,
            model: model,
            audio_seconds: audio_seconds,
            prompt_tokens: usage[:prompt_tokens],
            completion_tokens: usage[:completion_tokens],
            cached_tokens: usage[:cached_tokens]
          )
        else
          Ai::CostCalculator.calculate(
            provider: provider,
            model: model,
            prompt_tokens: usage[:prompt_tokens],
            completion_tokens: usage[:completion_tokens],
            cached_tokens: usage[:cached_tokens],
            cache_creation_tokens: usage[:cache_creation_tokens]
          )
        end
      end

      def charge_direct_run_credits(run, feature:, usage:, audio_seconds:, input_chars:)
        return if run.user.nil?

        meta = { "ai_run_id" => run.id, "feature" => feature.to_s }
        case feature.to_s
        when AiConstants::RunFeature::OCR
          CreditsService.charge_ocr(
            user: run.user,
            prompt_tokens: usage[:prompt_tokens],
            completion_tokens: usage[:completion_tokens],
            cost_usd: run.cost,
            metadata: meta
          )
        when AiConstants::RunFeature::DIARIZE
          CreditsService.charge_diarization(
            user: run.user,
            audio_seconds: audio_seconds,
            prompt_tokens: usage[:prompt_tokens],
            completion_tokens: usage[:completion_tokens],
            cost_usd: run.cost,
            metadata: meta
          )
        when AiConstants::RunFeature::TTS
          CreditsService.charge_tts(
            user: run.user,
            characters: input_chars,
            cost_usd: run.cost,
            metadata: meta
          )
        end
      rescue StandardError => e
        Rails.logger.warn("[AI-RUNS] direct credit deduction skipped for run #{run.id}: #{e.message}")
      end

      def charge_completed_run_credits(run, prompt_tokens, completion_tokens, cost)
        return if run.user.nil?

        meta = { "ai_run_id" => run.id, "feature" => run.feature }

        if run.feature.to_s == AiConstants::RunFeature::SUMMARIZE.to_s
          CreditsService.charge_summary(
            user: run.user,
            prompt_tokens: prompt_tokens,
            completion_tokens: completion_tokens,
            cost_usd: cost,
            metadata: meta
          )
        else
          CreditsService.charge_chat(
            user: run.user,
            prompt_tokens: prompt_tokens,
            completion_tokens: completion_tokens,
            cost_usd: cost,
            metadata: meta
          )
        end
      rescue StandardError => e
        Rails.logger.warn("[AI-RUNS] credit deduction skipped for run #{run.id}: #{e.message}")
      end
    end
  end
end
