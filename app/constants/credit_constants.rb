# frozen_string_literal: true

require "bigdecimal"

# app/constants/credit_constants.rb
module CreditConstants
  module Kind
    GRANT = "grant".freeze
    SPEND = "spend".freeze

    ALL = [ GRANT, SPEND ].freeze
  end

  module Source
    SIGNUP              = "signup".freeze
    BACKFILL            = "backfill".freeze
    PURCHASE            = "purchase".freeze
    CHECKOUT            = "checkout".freeze
    SUBSCRIPTION_RESET  = "subscription_reset".freeze
    TRANSCRIPTION    = "transcription".freeze
    DIARIZATION      = "diarization".freeze
    OCR              = "ocr".freeze
    TTS              = "tts".freeze
    MEETING_SUMMARY  = "meeting_summary".freeze
    CHAT             = "chat".freeze
    ADMIN_ADJUSTMENT = "admin_adjustment".freeze
  end

  module Pricing
    # Exact single unified credit scale:
    #   $0.20 = 6 credits ($1 = 30 credits, $20 = 600 credits, 80 hrs ≈ $16 API allowance = 480 credits)
    CREDITS_PER_USD                = BigDecimal("30")
    TRANSCRIPTION_CREDITS_PER_MIN  = BigDecimal("0.27")
    DEFAULT_SUMMARY_CREDITS        = BigDecimal("0.8")
    DEFAULT_CHAT_CREDITS           = BigDecimal("0.25")
    MIN_CHARGE_CREDITS             = BigDecimal("0.0001")
    PRECISION                      = 4
  end
end
