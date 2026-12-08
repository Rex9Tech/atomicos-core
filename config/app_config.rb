# frozen_string_literal: true

# config/app_config.rb
# ==============================================================================
# 🏛️ AtomicOS Core Centralized Application Configuration (Law U2 & Law U14)
# ==============================================================================
# Single source of truth for all environment variables, system timeouts, third-party
# provider keys, and hardware concurrency limits.
#
# Access strictly via typed, frozen constants:
#   AppConfig::PORT, AppConfig::CLIENT_BASE_URL, AppConfig::PRODUCT_DOMAIN
# ==============================================================================

begin
  require "active_support/core_ext/integer/time"
rescue LoadError
  # Running in minimal context without active_support loaded
end

module AppConfig
  # Helper to resolve non-empty env strings with fallbacks (no external gem dependency)
  env_or = ->(key, fallback = nil) {
    val = ENV[key]
    (val.nil? || val.strip.empty?) ? fallback : val.strip
  }

  # ----------------------------------------------------------------------------
  # 🔐 Security, Identity & Cryptography
  # ----------------------------------------------------------------------------
  SECRET_KEY_BASE              = env_or.call("RAILS_SECRET_KEY_BASE") || env_or.call("SECRET_KEY_BASE") || "secret-key-base"
  MASTER_KEY                  = env_or.call("RAILS_MASTER_KEY") || env_or.call("MASTER_KEY") || "master-key"
  JWT_SECRET_KEY              = env_or.call("RAILS_JWT_SECRET_KEY", "atomicos")
  JWT_TOKEN                   = ->(user) { Warden::JWTAuth::UserEncoder.new.call(user, :user, nil).first }

  # ----------------------------------------------------------------------------
  # 🌐 Server, Networking & Domains
  # ----------------------------------------------------------------------------
  RAILS_ENV                   = env_or.call("RAILS_ENV", "development")
  RAILS_LOG_LEVEL             = env_or.call("RAILS_LOG_LEVEL", "info")
  PORT                        = env_or.call("PORT", "3000").to_i
  APP_SLUG                    = env_or.call("APP_SLUG", "atomicos").freeze
  APP_DEEP_LINK_SCHEME        = env_or.call("APP_DEEP_LINK_SCHEME", "atomicos").freeze
  CLIENT_URL_SCHEMES          = [ "http://", "https://", "mailto:", "tel:", "#{APP_DEEP_LINK_SCHEME}://" ].freeze
  SERVER_URL_SCHEMES          = [ "http://", "https://", "mailto:", "tel:" ].freeze
  RAILS_SERVER_HOST           = env_or.call("RAILS_SERVER_HOST", "localhost")
  SERVER_BASE_URL             = env_or.call("RAILS_SERVER_BASE_URL", "http://localhost:3000")
  CLIENT_BASE_URL             = env_or.call("RAILS_CLIENT_BASE_URL", "http://localhost:4000")
  PRODUCT_DOMAIN              = env_or.call("PRODUCT_DOMAIN", nil)
  SERVER_TIMEZONE             = env_or.call("RAILS_TIMEZONE", "UTC").freeze
  CORS_ORIGINS                = env_or.call("CORS_ORIGINS", "").split(",").map(&:strip).reject(&:empty?).freeze
  CORS_ALLOW_LOCALHOST        = env_or.call("CORS_ALLOW_LOCALHOST") == "true"
  # Extra hosts for production (comma-separated; AtomicOS re-apply).
  # Kept as a raw string - config/environments/production.rb does the splitting
  # (ActiveSupport's Array#split would silently wrap an array, breaking it).
  APP_ALLOWED_HOSTS           = env_or.call("APP_ALLOWED_HOSTS", "")
  CI                          = !env_or.call("CI").nil?

  # ----------------------------------------------------------------------------
  # 🗄️ Database & Connection Pooling
  # ----------------------------------------------------------------------------
  RAILS_MAX_THREADS           = env_or.call("RAILS_MAX_THREADS", "7").to_i
  DB_POOL                     = env_or.call("DB_POOL", RAILS_MAX_THREADS.to_s).to_i
  DATABASE_URL                = env_or.call("RAILS_DATABASE_URL") || env_or.call("DATABASE_URL")
  TEST_DATABASE_URL           = env_or.call("RAILS_TEST_DATABASE_URL") || DATABASE_URL&.sub(%r{/[^/]+\z}, "/atomicos_core_test")

  # ----------------------------------------------------------------------------
  # ⚡ Solid Queue, Concurrency & Workers
  # ----------------------------------------------------------------------------
  WEB_CONCURRENCY             = env_or.call("WEB_CONCURRENCY", "1")
  SOLID_QUEUE_IN_PUMA         = !env_or.call("SOLID_QUEUE_IN_PUMA").nil? && env_or.call("SOLID_QUEUE_IN_PUMA") != "0" && env_or.call("SOLID_QUEUE_IN_PUMA") != "false"
  SOLID_QUEUE_SHUTDOWN_TIMEOUT = env_or.call("SOLID_QUEUE_SHUTDOWN_TIMEOUT", "30").to_i.then { |s| s.respond_to?(:seconds) ? s.seconds : s }
  SOLID_QUEUE_FIBERS          = env_or.call("SOLID_QUEUE_FIBERS", "50").to_i
  SOLID_QUEUE_POLLING_INTERVAL = env_or.call("SOLID_QUEUE_POLLING_INTERVAL", "0.1").to_f
  SOLID_QUEUE_MAINTENANCE_THREADS = env_or.call("SOLID_QUEUE_MAINTENANCE_THREADS", "2").to_i
  MEDIA_QUEUE_THREADS         = env_or.call("MEDIA_QUEUE_THREADS", "2").to_i
  DATA_SYNC_SCHEDULE          = env_or.call("DATA_SYNC_SCHEDULE", "at 3:00am every Sunday")
  PIDFILE                     = env_or.call("PIDFILE", nil)

  # ----------------------------------------------------------------------------
  # ⏱️ Session Lifecycles & Security Timeouts (Runtime session timeout in settings)
  # ----------------------------------------------------------------------------
  JWT_EXPIRATION              = env_or.call("JWT_EXPIRATION", (30 * 24 * 60 * 60).to_s).to_i.then { |s| s.respond_to?(:seconds) ? s.seconds : s }
  PASSWORD_RESET_WITHIN       = env_or.call("PASSWORD_RESET_WITHIN", (60 * 60).to_s).to_i.then { |s| s.respond_to?(:seconds) ? s.seconds : s }
  ALLOW_UNCONFIRMED_ACCESS_FOR = env_or.call("ALLOW_UNCONFIRMED_ACCESS_FOR", (24 * 60 * 60).to_s).to_i.then { |s| s.respond_to?(:seconds) ? s.seconds : s }

  # ----------------------------------------------------------------------------
  # 📦 Distributed Media & Object Storage
  # ----------------------------------------------------------------------------
  STORAGE_PROVIDER            = env_or.call("STORAGE_PROVIDER", "garage")

  # Garage S3 Self-Hosted Storage
  S3_BUCKET                   = env_or.call("S3_BUCKET", "atomicos")
  S3_ENDPOINT                 = env_or.call("S3_ENDPOINT", "http://garage:3100")
  S3_PUBLIC_ENDPOINT          = env_or.call("S3_PUBLIC_ENDPOINT", "http://localhost:3100")
  S3_REGION                   = env_or.call("S3_REGION", "garage")
  S3_FOLDER_PREFIX            = env_or.call("S3_FOLDER_PREFIX", (RAILS_ENV == "development" ? "dev" : nil))
  S3_ACCESS_KEY               = env_or.call("S3_ACCESS_KEY", "")

  s3_raw_secret = env_or.call("S3_SECRET_KEY", "")
  if s3_raw_secret =~ /\A([0-9a-f]{64})/i
    S3_SECRET_KEY             = $1
  else
    S3_SECRET_KEY             = s3_raw_secret
  end

  s3_admin_ep = env_or.call("S3_ADMIN_ENDPOINT")
  if s3_admin_ep.nil? && s3_raw_secret =~ /S3_ADMIN_ENDPOINT=([^\s]+)/
    s3_admin_ep = $1
  end
  S3_ADMIN_ENDPOINT           = s3_admin_ep || "http://garage:3101"
  S3_ADMIN_TOKEN              = env_or.call("S3_ADMIN_TOKEN", nil)

  # Cloudinary Storage
  CLOUDINARY_CLOUD_NAME       = env_or.call("CLOUDINARY_CLOUD_NAME", "")
  CLOUDINARY_API_KEY          = env_or.call("CLOUDINARY_API_KEY", "")
  CLOUDINARY_API_SECRET       = env_or.call("CLOUDINARY_API_SECRET", "")

  # Local Storage
  LOCAL_STORAGE_PATH          = env_or.call("LOCAL_STORAGE_PATH", File.expand_path("../storage", __dir__))

  # Media Hardware Flags (limits/encoding parameters live in settings)
  MEDIA_CONTAINER_ENABLED     = env_or.call("MEDIA_CONTAINER_ENABLED", "true") == "true"
  GARAGE_CONTAINER_ENABLED    = env_or.call("GARAGE_CONTAINER_ENABLED", "true") == "true"

  # Meeting Transcript Chunking, Live Speech Limits & Map-Reduce Summarization
  MEETING_TRANSCRIPT_MAX_CHARS            = env_or.call("MEETING_TRANSCRIPT_MAX_CHARS", "8000").to_i
  MEETING_TRANSCRIPT_MAX_SEGMENTS         = env_or.call("MEETING_TRANSCRIPT_MAX_SEGMENTS", "100").to_i
  AI_SUMMARY_CHUNK_MAX_CHARS              = env_or.call("AI_SUMMARY_CHUNK_MAX_CHARS", "12000").to_i
  SPEECH_LIVE_IDLE_TIMEOUT_SECONDS        = env_or.call("SPEECH_LIVE_IDLE_TIMEOUT_SECONDS", "30").to_i
  SPEECH_LIVE_MAX_SESSION_SECONDS         = env_or.call("SPEECH_LIVE_MAX_SESSION_SECONDS", "480").to_i
  SPEECH_LIVE_DIARIZATION_BUFFER_SECONDS  = env_or.call("SPEECH_LIVE_DIARIZATION_BUFFER_SECONDS", "300").to_i
  SPEECH_LIVE_DIARIZATION_WINDOW_SECONDS  = env_or.call("SPEECH_LIVE_DIARIZATION_WINDOW_SECONDS", "60").to_i
  SPEECH_LIVE_DIARIZATION_MIN_SECONDS     = env_or.call("SPEECH_LIVE_DIARIZATION_MIN_SECONDS", "8").to_i

  # ----------------------------------------------------------------------------
  # 💳 Payments & Stripe (Checkout paths & batch limits live in settings)
  # ----------------------------------------------------------------------------
  STRIPE_SECRET_KEY           = env_or.call("STRIPE_SECRET_KEY", "")
  STRIPE_PUBLISHABLE_KEY      = env_or.call("STRIPE_PUBLISHABLE_KEY", "")
  STRIPE_WEBHOOK_SECRET       = env_or.call("STRIPE_WEBHOOK_SECRET", "")

  # ===== Payments (MyanMyanPay) =====
  MMPAY_APP_ID                = env_or.call("MMPAY_APP_ID", "")
  MMPAY_PUBLISHABLE_KEY       = env_or.call("MMPAY_PUBLISHABLE_KEY", "")
  MMPAY_SECRET_KEY            = env_or.call("MMPAY_SECRET_KEY", "")
  MMPAY_API_BASE_URL          = env_or.call("MMPAY_API_BASE_URL", "https://ezapi.myanmyanpay.com")

  # ----------------------------------------------------------------------------
  # 📧 Email Delivery Secrets & SMTP Transport (Provider/sender live in settings)
  # ----------------------------------------------------------------------------
  BREVO_API_KEY               = env_or.call("BREVO_API_KEY", "")
  SMTP_ADDRESS                = env_or.call("SMTP_ADDRESS", "smtp.gmail.com")
  SMTP_PORT                   = env_or.call("SMTP_PORT", "587").to_i
  SMTP_DOMAIN                 = env_or.call("SMTP_DOMAIN", "atomicos.io")
  SMTP_USERNAME               = env_or.call("SMTP_USERNAME", "")
  SMTP_PASSWORD               = env_or.call("SMTP_PASSWORD", "")

  # ----------------------------------------------------------------------------
  # 🔔 Push Notifications (OneSignal) Secrets (Sound & retention live in settings)
  # ----------------------------------------------------------------------------
  ONE_SIGNAL_APP_ID           = env_or.call("ONE_SIGNAL_APP_ID", "")
  ONE_SIGNAL_API_KEY          = env_or.call("ONE_SIGNAL_API_KEY", "")

  # ----------------------------------------------------------------------------
  # 🤖 AI Provider Keys (Base URLs, models, default & registry live in settings)
  # ----------------------------------------------------------------------------
  DEEPSEEK_API_KEY            = env_or.call("DEEPSEEK_API_KEY", "")
  GEMINI_API_KEY              = env_or.call("GEMINI_API_KEY", "")
  # Native Gemini API root for Speech/Diarizer endpoints (LLMs use OpenAI-compat setting).
  GEMINI_BASE_URL             = env_or.call("GEMINI_BASE_URL", "https://generativelanguage.googleapis.com")
  OPENAI_API_KEY              = env_or.call("OPENAI_API_KEY", "")
  ANTHROPIC_API_KEY           = env_or.call("ANTHROPIC_API_KEY", "")

  # ----------------------------------------------------------------------------
  # 🎙️ Speech Services Secrets (Azure region/language/voice live in settings)
  # ----------------------------------------------------------------------------
  AZURE_SPEECH_KEY            = env_or.call("AZURE_SPEECH_KEY", "")

  # ----------------------------------------------------------------------------
  # 🤖 AI & STT provider routing (AtomicOS re-apply)
  # ----------------------------------------------------------------------------
  # The mobile stack routes batch STT through OpenRouter's paid key and
  # keeps the direct Gemini session for live STT (see SpeechService::OpenRouterSpeech).
  OPENROUTER_API_KEY          = env_or.call("OPENROUTER_API_KEY", "")
  OPENROUTER_BASE_URL         = env_or.call("OPENROUTER_BASE_URL", "https://openrouter.ai/api")
  OPENROUTER_MODEL            = env_or.call("OPENROUTER_MODEL", "google/gemini-3.8-flash")
  OPENROUTER_FALLBACK_MODEL   = env_or.call("OPENROUTER_FALLBACK_MODEL", "google/gemini-3.5-flash")
  OPENROUTER_STT_MODEL        = env_or.call("OPENROUTER_STT_MODEL", "google/gemini-3.5-transcribe")
  SPEECH_STT_PROVIDER         = env_or.call("SPEECH_STT_PROVIDER", "azure")

  # gemini-3.5-flash is the batch-STT workhorse: the dedicated
  # gemini-3.5-transcribe model is quota-blocked on the project's key (429)
  # and answers empty candidates when it does respond.
  GEMINI_STT_MODEL            = env_or.call("GEMINI_STT_MODEL", "gemini-3.5-flash")
  GEMINI_LIVE_MODEL           = env_or.call("GEMINI_LIVE_MODEL", "gemini-3.5-transcribe-live")
  # Live transcription is billed by audio duration (≈$1 per 1M audio tokens
  # at ~25 tokens/sec); used by Ai::RunService for ai_runs "transcribe"
  # cost estimates - tune to the provider's current rate card.
  GEMINI_LIVE_AUDIO_USD_PER_MINUTE = env_or.call("GEMINI_LIVE_AUDIO_USD_PER_MINUTE", "0.0015")
  GEMINI_STT_FALLBACK_MODEL   = env_or.call("GEMINI_STT_FALLBACK_MODEL", "gemini-3.5-flash-lite")
  # Live speaker diarization (see SpeechService::Diarizer); audio-understanding
  # model, not the transcribe model - the transcribe endpoint has no labels.
  GEMINI_DIARIZATION_MODEL    = env_or.call("GEMINI_DIARIZATION_MODEL", "gemini-3.5-flash")
  GEMINI_DIARIZATION_FALLBACK_MODEL = env_or.call("GEMINI_DIARIZATION_FALLBACK_MODEL", "gemini-3.5-flash-lite")
  GEMINI_CHAT_FALLBACK_MODEL  = env_or.call("GEMINI_CHAT_FALLBACK_MODEL", "gemini-3.5-flash")
  GEMINI_THINKING_BUDGET      = env_or.call("GEMINI_THINKING_BUDGET", "0").to_i
  GEMINI_INLINE_MAX_BYTES     = env_or.call("GEMINI_INLINE_MAX_BYTES", (15 * 1024 * 1024).to_s).to_i

  # ----------------------------------------------------------------------------
  # 📊 Telemetry & Observability (Store URLs live in settings)
  # ----------------------------------------------------------------------------
  DASHBOARD_BASE_URL          = env_or.call("DASHBOARD_BASE_URL", nil)
  APP_VERSION                 = env_or.call("APP_VERSION", nil)
  GIT_SHA                     = env_or.call("GIT_SHA", nil)
  DISCORD_WEBHOOK_URL         = env_or.call("DISCORD_WEBHOOK_URL", nil)
  # ----------------------------------------------------------------------------
  # 👑 Initial Super Admin Seeding
  # ----------------------------------------------------------------------------
  SEED_SUPER_ADMIN_EMAIL      = env_or.call("SEED_SUPER_ADMIN_EMAIL", nil)
  SEED_SUPER_ADMIN_PASSWORD   = env_or.call("SEED_SUPER_ADMIN_PASSWORD", nil)
  SEED_SUPER_ADMIN_USERNAME   = env_or.call("SEED_SUPER_ADMIN_USERNAME", nil)

  # ----------------------------------------------------------------------------
  # 🛡️ Diagnostics & Boot Guard
  # ----------------------------------------------------------------------------
  ENFORCE_BOOT_GUARD          = env_or.call("ENFORCE_BOOT_GUARD") == "true"
  TEST_BOOT_GUARD             = env_or.call("TEST_BOOT_GUARD") == "true"
  QUIET_BOOT                  = env_or.call("QUIET_BOOT") == "true"

  # ----------------------------------------------------------------------------
  # 🔗 URL Construction Helpers
  # ----------------------------------------------------------------------------
  class << self
    def client_url(path = nil)
      base = CLIENT_BASE_URL.to_s.chomp("/")
      return base if path.blank?

      p = path.to_s.strip
      return p if p.start_with?(*CLIENT_URL_SCHEMES)

      p = "/#{p}" unless p.start_with?("/")
      "#{base}#{p}"
    end

    def server_url(path = nil)
      base = SERVER_BASE_URL.to_s.chomp("/")
      return base if path.blank?

      p = path.to_s.strip
      return p if p.start_with?(*SERVER_URL_SCHEMES)

      p = "/#{p}" unless p.start_with?("/")
      "#{base}#{p}"
    end
  end
end
