# app/services/speech_service/client.rb

module SpeechService
  class Client
    class << self
      def speech_to_text_from_file(audio:, language: nil)
        stt_provider.speech_to_text_from_file(audio: audio, language: language)
      end

      def speech_to_text_from_url(audio_url:, language: nil)
        stt_provider.speech_to_text_from_url(audio_url: audio_url, language: language)
      end

      # TTS stays on Azure regardless of the STT provider switch - Gemini
      # transcription voices and Azure's neural voices are not interchangeable.
      # Strip Markdown formatting so voices never read out "hashtag", "asterisk",
      # backticks, or raw URLs.
      def text_to_speech(text:, voice_name: nil)
        clean_text = sanitize_for_speech(text)
        azure_provider.text_to_speech(text: clean_text, voice_name: voice_name)
      end

      # Converts Markdown-formatted AI responses into clean, natural spoken text.
      def sanitize_for_speech(raw)
        s = raw.to_s.dup
        return "" if s.strip.empty?

        # Normalize line endings
        s.gsub!(/\r\n?/, "\n")
        # Remove fenced code block delimiters while keeping inner code readable
        s.gsub!(/```[a-zA-Z0-9_-]*\n?/, "")
        s.gsub!(/```/, "")
        # Images: ![alt](url) -> alt
        s.gsub!(/!\[([^\]]*)\]\([^)]*\)/, '\1')
        # Links: [label](url) -> label
        s.gsub!(/\[([^\]]+)\]\([^)]*\)/, '\1')
        # Bare URLs
        s.gsub!(%r{https?://\S+}, "")
        # Inline code: `code` -> code
        s.gsub!(/`([^`]+)`/, '\1')
        # Horizontal rules
        s.gsub!(/^\s*(?:[-*_]\s*){3,}$/, "")
        # Table separator rows like | --- | --- |
        s.gsub!(/^\s*\|?(?:\s*:?-+:?\s*\|)+\s*:?-+:?\s*\|?\s*$/, "")
        # Table pipes -> comma pauses
        s.gsub!(/^\s*\|/, "")
        s.gsub!(/\|\s*$/, "")
        s.gsub!(/\s*\|\s*/, ", ")
        # ATX headings: ### Title -> Title.
        s.gsub!(/^\s{0,3}\#{1,6}\s+(.+?)\s*\#*\s*$/) do
          heading = Regexp.last_match(1).strip
          heading.end_with?(".", "!", "?", "။") ? heading : "#{heading}."
        end
        # Blockquote markers
        s.gsub!(/^\s*>\s?/, "")
        # Task checkboxes & list bullets (- [ ] / - [x] / - / * / • / 1.)
        s.gsub!(/^\s*[-*•]\s*\[[ xX]\]\s*/, "")
        s.gsub!(/^\s*[-*•]\s+/, "")
        s.gsub!(/^\s*\d+\.\s+/, "")
        # Bold / italic / strikethrough markers
        s.gsub!(/\*\*(.+?)\*\*/m, '\1')
        s.gsub!(/__(.+?)__/m, '\1')
        s.gsub!(/~~(.+?)~~/m, '\1')
        s.gsub!(/(?<!\w)\*([^*\n]+)\*(?!\w)/, '\1')
        s.gsub!(/(?<!\w)_([^_\n]+)_(?!\w)/, '\1')
        # Stray remaining formatting symbols
        s.gsub!(/[*_`~#]/, "")
        # Collapse extra blank lines & spaces cleanly
        s.gsub!(/\n{3,}/, "\n\n")
        s.gsub!(/[ \t]{2,}/, " ")
        s.strip
      end

      def start_live_stt(language: nil, on_event:, socket: nil, custom_vocabulary: [])
        stt_provider.start_live_stt(
          language: language,
          on_event: on_event,
          socket: socket,
          custom_vocabulary: custom_vocabulary
        )
      end

      def enqueue_message_tts(message)
        message.tts_status = Chat::Message::STATUSES[:queued]
        message.tts_error = nil
        message.save!

        job = Speech::ProcessTtsJob.perform_later(message.id)
        { message: message, job_id: job.job_id }
      end

      # Provider/model pair for live STT WebSocket sessions.
      def live_transcribe_route
        case active_stt_provider_key
        when "gemini", "openrouter"
          { provider: AiConstants::Provider::GEMINI, model: AppConfig::GEMINI_LIVE_MODEL }
        else
          { provider: AiConstants::Provider::AZURE, model: "azure-speech" }
        end
      end

      # Provider/model pair for batch audio file/URL transcription.
      def batch_transcribe_route
        case active_stt_provider_key
        when "gemini"
          { provider: AiConstants::Provider::GEMINI, model: AppConfig::GEMINI_STT_MODEL }
        when "openrouter"
          { provider: AiConstants::Provider::OPENROUTER, model: AppConfig::OPENROUTER_STT_MODEL }
        else
          { provider: AiConstants::Provider::AZURE, model: "azure-speech" }
        end
      end

      # Provider/model pair for post-finish speaker diarization.
      def diarization_route
        { provider: AiConstants::Provider::GEMINI, model: AppConfig::GEMINI_DIARIZATION_MODEL }
      end

      def active_stt_provider_key
        case AppConfig::SPEECH_STT_PROVIDER.to_s.downcase
        when "gemini" then "gemini"
        when "openrouter" then "openrouter"
        else "azure"
        end
      end

      private

      # Live + batch transcription follow SPEECH_STT_PROVIDER ("azure" |
      # "gemini" | "openrouter"); TTS is pinned to Azure.
      def stt_provider
        case active_stt_provider_key
        when "gemini" then gemini_provider
        when "openrouter" then open_router_provider
        else azure_provider
        end
      end

      def provider
        @provider ||= NovaSpeech.new
      end

      def azure_provider
        @azure_provider ||= AzureSpeech.new
      end

      def gemini_provider
        @gemini_provider ||= GeminiSpeech.new
      end

      def open_router_provider
        @open_router_provider ||= OpenRouterSpeech.new
      end
    end
  end
end
