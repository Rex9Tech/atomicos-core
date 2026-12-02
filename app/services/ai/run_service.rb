# frozen_string_literal: true

# app/services/ai/run_service.rb
module Ai
  class RunService
    Error = Class.new(StandardError)

    class << self
      def list(params = {})
        scope = Ai::Run.includes(:profile, :user, :chat_message)
        scope = scope.where(feature: params[:feature]) if params[:feature].present? && params[:feature] != "all"
        scope = scope.where(status: params[:status]) if params[:status].present? && params[:status] != "all"
        scope = scope.where(provider: params[:provider]) if params[:provider].present? && params[:provider] != "all"
        scope = scope.where(model: params[:model]) if params[:model].present? && params[:model] != "all"
        scope = scope.where(ai_profile_id: params[:profile_id]) if params[:profile_id].present?
        scope = scope.where(user_id: params[:user_id]) if params[:user_id].present?
        if params[:search].present?
          scope = scope.where("ai_runs.model ILIKE :q OR ai_runs.feature ILIKE :q", q: "%#{params[:search]}%")
        end
        scope
      end

      def find(id)
        Ai::Run.includes(:profile, :user, :chat_message).find(id)
      end

      def execute_chat(user:, feature:, profile_key:, messages:, chat_message: nil, prompt_values: {}, request_metadata: {})
        profile = Ai::ProfileService.resolve!(profile_key)
        prepared_messages = with_system_prompt(profile, messages, prompt_values)
        llm_messages = Ai::ToonService.prepare_messages_for_llm(prepared_messages)
        run = create_run!(user, profile, feature, llm_messages, chat_message, request_metadata)
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        result = Ai::Providers::Client.chat(
          provider: profile.provider,
          messages: llm_messages,
          model: profile.model,
          temperature: profile.temperature.to_f,
          max_tokens: profile.max_output_tokens,
          timeout_seconds: profile.timeout_seconds
        )

        latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
        choice = result.dig("choices", 0) || {}
        message_obj = choice["message"] || {}
        output = message_obj["content"].to_s

        if result[:error].present?
          fail_run!(run, result[:error], latency_ms, result)
        elsif output.blank?
          finish_reason = choice["finish_reason"]
          error_msg = if finish_reason == "length"
            "AI provider token limit exceeded during generation (finish_reason: length)"
          else
            ::MessageService::Ai.t(::MessageService::Ai::NO_RESPONSE)
          end
          fail_run!(run, error_msg, latency_ms, result)
          result[:error] = error_msg
        else
          converted_output = Ai::ToonService.toon_to_json(output)
          message_obj["content"] = converted_output
          complete_run!(run, result, latency_ms)
        end
        result
      rescue StandardError => error
        latency_ms = started_at ? ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round : nil
        fail_run!(run, error.message, latency_ms) if run
        raise
      end

      # Text summarization (meeting transcripts, atom processing, …): records
      # an ai_runs row (feature: "summarize") with tokens, latency and the
      # OpenRouter-priced cost, so admins can audit summary usage alongside chat.
      def execute_summarize(user:, text:, profile_key: nil, locale: nil, request_metadata: {})
        profile = Ai::ProfileService.resolve!(profile_key)
        language = summary_language_for(locale)
        messages = [
          {
            role: AiConstants::ChatRole::SYSTEM,
            content: format(
              AiConstants::AiPrompt::SUMMARIZE_MARKDOWN,
              today: Time.zone.today.strftime("%A, %Y-%m-%d"),
              language: language
            )
          },
          { role: AiConstants::ChatRole::USER, content: text.to_s.truncate(12_000) }
        ]
        run = create_run!(user, profile, AiConstants::RunFeature::SUMMARIZE, messages, nil, request_metadata)
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        result = Ai::Providers::Client.chat(
          provider: profile.provider,
          messages: messages,
          model: profile.model,
          temperature: 0.5,
          max_tokens: 3_000,
          timeout_seconds: profile.timeout_seconds
        )

        latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
        output = AiService::Client.text_from(result)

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

      # ---- Live transcription (SpeechLiveChannel) --------------------------
      # One ai_runs row per live STT session (feature "transcribe") so admins
      # can audit duration and cost alongside chat/summarize runs. These are
      # speech sessions, not LLM calls, so they carry no AI profile.

      def start_transcribe(user:, provider:, model:, request_metadata: {})
        Ai::Run.create!(
          user: user,
          profile: nil,
          feature: AiConstants::RunFeature::TRANSCRIBE,
          provider: provider,
          model: model,
          status: AiConstants::RunStatus::PROCESSING,
          request_metadata: request_metadata
        )
      end

      # Finalizes a live-transcription run; auditing never breaks the speech
      # path — worst case the row keeps its "processing" status.
      def finish_transcribe(run, audio_seconds: nil, transcript_chars: nil, latency_ms: nil, error: nil)
        metadata = run.request_metadata.to_h
        metadata["audio_seconds"] = audio_seconds.round(2) if audio_seconds.present?

        cost = transcribe_cost(run, audio_seconds)
        run.update!(
          status: error.present? ? AiConstants::RunStatus::FAILED : AiConstants::RunStatus::COMPLETED,
          output_chars: transcript_chars.to_i,
          latency_ms: latency_ms,
          error: error,
          cost_usd: cost,
          request_metadata: metadata
        )

        if error.blank? && run.user.present? && audio_seconds.to_f.positive?
          CreditsService.charge_transcription(
            user: run.user,
            audio_seconds: audio_seconds,
            cost_usd: cost,
            metadata: { "ai_run_id" => run.id }
          )
        end

        run
      rescue StandardError => e
        Rails.logger.warn("[AI-RUNS] transcribe finalize failed: #{e.message}")
        nil
      end

      private

      def summary_language_for(locale)
        code = (locale.presence || I18n.locale).to_s.downcase.split(/[-_,;\s]/).first
        case code
        when "my" then "Burmese (Myanmar language)"
        else "English"
        end
      end

      def with_system_prompt(profile, messages, prompt_values)
        prompt = Ai::ProfileService.prompt_for(profile, **prompt_values)
        return messages if prompt.blank?
        return messages if messages.any? { |msg| msg[:role] == AiConstants::ChatRole::SYSTEM || msg["role"] == AiConstants::ChatRole::SYSTEM }

        [ { role: AiConstants::ChatRole::SYSTEM, content: prompt }, *messages ]
      end

      def create_run!(user, profile, feature, messages, chat_message, request_metadata)
        Ai::Run.create!(
          user: user,
          profile: profile,
          chat_message: chat_message,
          feature: feature,
          provider: profile.provider,
          model: profile.model,
          status: AiConstants::RunStatus::PROCESSING,
          input_messages_count: messages.size,
          input_chars: messages.sum { |msg| msg[:content].to_s.length + msg["content"].to_s.length },
          request_metadata: request_metadata
        )
      end

      def complete_run!(run, result, latency_ms)
        usage = result["usage"] || {}
        choice = result.dig("choices", 0) || {}
        message_obj = choice["message"] || {}
        output = message_obj["content"].to_s
        cost = cost_for(run, usage)
        run.update!(
          status: AiConstants::RunStatus::COMPLETED,
          output_chars: output.length,
          prompt_tokens: usage["prompt_tokens"],
          completion_tokens: usage["completion_tokens"],
          total_tokens: usage["total_tokens"],
          latency_ms: latency_ms,
          error: nil,
          cost_usd: cost
        )

        charge_completed_run_credits(run, usage, cost)
      end

      def charge_completed_run_credits(run, usage, cost)
        return if run.user.nil?

        prompt_tokens = usage["prompt_tokens"].to_i
        completion_tokens = usage["completion_tokens"].to_i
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

      def fail_run!(run, error, latency_ms, result = nil)
        usage = result ? (result["usage"] || {}) : {}
        run.update!(
          status: AiConstants::RunStatus::FAILED,
          output_chars: 0,
          prompt_tokens: usage["prompt_tokens"],
          completion_tokens: usage["completion_tokens"],
          total_tokens: usage["total_tokens"],
          latency_ms: latency_ms,
          error: error,
          cost_usd: cost_for(run, usage)
        )
      end

      # USD estimate via the OpenRouter catalog; nil-safe.
      def cost_for(run, usage)
        Ai::PricingService.cost_usd(
          model: run.model,
          prompt_tokens: usage["prompt_tokens"],
          completion_tokens: usage["completion_tokens"]
        )
      end

      # Live transcription cost: duration-priced. The configured rate card
      # covers the Gemini Live API, so other providers show "—" for now.
      def transcribe_cost(run, audio_seconds)
        return nil unless run.provider == AiConstants::Provider::GEMINI

        Ai::PricingService.transcribe_cost_usd(audio_seconds: audio_seconds)
      end
    end
  end
end
