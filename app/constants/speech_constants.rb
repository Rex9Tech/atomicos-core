# frozen_string_literal: true

# app/constants/speech_constants.rb
require "rbconfig"

module SpeechConstants
  module Live
    TYPE_PARTIAL = "partial".freeze
    TYPE_FINAL = "final".freeze
    TYPE_DIARIZED = "diarized".freeze
    TYPE_ERROR = "error".freeze

    PATH_SPEECH_CONFIG = "speech.config".freeze
    PATH_AUDIO = "audio".freeze
    PATH_HYPOTHESIS = "speech.hypothesis".freeze
    PATH_PHRASE = "speech.phrase".freeze

    HEADER_SUBSCRIPTION_KEY = "Ocp-Apim-Subscription-Key".freeze
    HEADER_CONNECTION_ID = "X-ConnectionId".freeze
    AUDIO_CONTENT_TYPE = "audio/x-wav".freeze
    CONFIG_CONTENT_TYPE = "application/json; charset=utf-8".freeze

    AUDIO_SAMPLE_RATE = 16_000
    AUDIO_BITS_PER_SAMPLE = 16
    AUDIO_CHANNELS = 1
    # PCM16 mono @16k → 32,000 bytes per audio second (cost telemetry).
    AUDIO_BYTES_PER_SECOND = AUDIO_SAMPLE_RATE * (AUDIO_BITS_PER_SAMPLE / 8) * AUDIO_CHANNELS
    # Azure caps one audio message at 8192 bytes including its header block.
    MAX_AUDIO_CHUNK_BYTES = 4096
    # Live audio has no known length, so the RIFF size fields stay maxed out.
    RIFF_STREAM_SIZE = 0xFFFFFFFF

    RECOGNITION_PATH = "/speech/recognition/conversation/cognitiveservices/v1".freeze
    AZURE_HOST_TEMPLATE = "wss://%<region>s.stt.speech.microsoft.com".freeze
    FORMAT = "simple".freeze
    STREAM_PREFIX = "speech_live_user".freeze
    SYSTEM_NAME = "#{AppConfig::APP_SLUG}-core".freeze
    SYSTEM_VERSION = (AppConfig::APP_VERSION.presence || "1.0.0").freeze
    OS_PLATFORM = case RbConfig::CONFIG["host_os"].to_s.downcase
    when /darwin/ then "macOS"
    when /linux/ then "Linux"
    when /mswin|mingw|cygwin/ then "Windows"
    else "Unknown"
    end.freeze

    # Speaker diarization happens over recent audio windows: the streaming
    # provider transcribes but cannot label voices, so finalized turns trigger
    # a Gemini audio-understanding pass (SpeechService::Diarizer) whose labeled
    # segments are pushed to the client as "diarized" events. Every window
    # carries short voice samples of the speakers known so far so the model
    # keeps their numbers stable across windows.
    DIARIZATION_MIN_GAP_SECONDS = 8
    DIARIZATION_MAX_SPEAKERS = 6
    DIARIZATION_SAMPLE_SECONDS = 3

    def self.idle_timeout_seconds
      SettingService.get(SettingConstants::Keys::SPEECH_LIVE_IDLE_TIMEOUT_SECONDS).to_i
    end

    def self.max_session_seconds
      SettingService.get(SettingConstants::Keys::SPEECH_LIVE_MAX_SESSION_SECONDS).to_i
    end

    def self.diarization_buffer_seconds
      SettingService.get(SettingConstants::Keys::SPEECH_LIVE_DIARIZATION_BUFFER_SECONDS).to_i
    end

    def self.diarization_window_seconds
      SettingService.get(SettingConstants::Keys::SPEECH_LIVE_DIARIZATION_WINDOW_SECONDS).to_i
    end

    def self.diarization_min_seconds
      SettingService.get(SettingConstants::Keys::SPEECH_LIVE_DIARIZATION_MIN_SECONDS).to_i
    end
  end

  module Stt
    AUDIO = "audio".freeze
    AUDIO_URL = "audioUrl".freeze
  end

  module Tts
    CONTENT_TYPE = "audio/mpeg".freeze
    FILENAME = "speech.mp3".freeze

    TEXT = "text".freeze
    VOICE_NAME = "voiceName".freeze
    RETURN_FILE = "returnFile".freeze
    AUDIO = "audio".freeze

    # Azure Speech REST synthesis
    AZURE_HOST_TEMPLATE = "https://%<region>s.tts.speech.microsoft.com".freeze
    AZURE_PATH = "/cognitiveservices/v1".freeze
    AZURE_OUTPUT_FORMAT = "audio-16khz-128kbitrate-mono-mp3".freeze
    AZURE_SSML_CONTENT_TYPE = "application/ssml+xml".freeze
    AZURE_USER_AGENT = "atomicos-core".freeze
    HEADER_OUTPUT_FORMAT = "X-Microsoft-OutputFormat".freeze
    HEADER_USER_AGENT = "User-Agent".freeze
  end

  module Speaker
    GENERIC_PATTERN = /\A(?:speaker|unknown|person|participant|voice)(?:\s*\d+)?\z/i
    ADJECTIVES = %w[
      Blazing Burning Little Cosmic Swift Gentle Golden Mighty
      Clever Silver Brave Breezy Silent Bright Steady Wild
    ].freeze
    ANIMALS = %w[
      Fox Tiger Rabbit Panda Falcon Bear Otter Wolf
      Owl Dolphin Lion Koala Hawk Lynx Stag Heron
    ].freeze
  end

  module VoiceTarget
    USER    = "user".freeze
    CONTACT = "contact".freeze

    ALL = [ USER, CONTACT ].freeze
  end

  module Mmi
    VOCABULARY_LIMIT = 80
    VOCABULARY_MAX_LENGTH = 60
    SPACE_VOCABULARY_LIMIT = 15
    CONTACT_VOCABULARY_LIMIT = 25

    CORE_VOCABULARY = [
      "AtomicOS", "Atom", "Atom go", "Space", "meeting", "meeting note",
      "summary", "transcript", "reminder", "screenshot", "PDF", "file",
      "document", "upload", "deadline", "follow-up", "action items", "sprint",
      "QA", "API", "AI", "latest version", "version", "deploy", "production",
      "staging", "review", "budget", "invoice", "client", "roadmap", "ticket",
      "bug", "portal", "dashboard"
    ].freeze

    TRANSCRIPTION_RULES = <<~RULES.freeze
      Mixed-Multilingual Intelligence (MMI) transcription rules:
      - Speakers often code-switch rapidly within the same sentence (for example: သားကြီး AI latest version က အရမ်းလန်းနေရောပဲ မင်း try ပြီးပြီလား).
      - ALWAYS transcribe Burmese/Myanmar speech strictly in standard Myanmar Unicode script (မြန်မာ).
      - NEVER romanize or phonetically transliterate Burmese into Latin letters (never write approximations like "Mingla ba", "chan lo ro ga", or "ba be ya").
      - Keep English, Chinese, adopted/loan words, acronyms, brand/product names, and technical terms verbatim in their original script (such as AI, latest version, try, meeting note, File, screenshot, QA, API).
      - NEVER drift into unrelated languages or scripts (such as Hindi/Devanagari, Thai, or Spanish) on Burmese/English mixed audio.
    RULES
  end
end
