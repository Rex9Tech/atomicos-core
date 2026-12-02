# frozen_string_literal: true

# app/services/credits_service.rb
#
# The credit ledger for AtomicOS. Balances live on users.credits (integer
# Actual Credits for exact, drift-free arithmetic); every movement is recorded
# in credit_transactions (audit trail).
#
# Conversion & Pricing Model:
# - 1,000 Actual Credits = $0.30 API Cost Allowance ($0.0003 / Actual Credit)
# - 1 Customer Credit = 100 Actual Credits (1:100 display conversion)
# - Standard 60-minute meeting (~600 Actual Credits = 6 Customer Credits):
#     * Transcription (duration-based): ~240 Actual Credits (4 / min)
#     * AI Summary (token-based):       ~80 Actual Credits
#     * AI Chat (token-based, 10 Qs):   ~250 Actual Credits (~25 / Q)
# - Customers are only charged for services they actually use.
class CreditsService
  class InsufficientCredits < StandardError; end

  ACTUAL_CREDITS_PER_CUSTOMER_CREDIT = 100
  ACTUAL_CREDITS_PER_USD = 1_000.0 / 0.30 # 1,000 Actual Credits = $0.30 API allowance
  TRANSCRIPTION_ACTUAL_CREDITS_PER_MINUTE = 4.0 # 240 Actual Credits per 60-min meeting
  DEFAULT_SUMMARY_ACTUAL_CREDITS = 80
  DEFAULT_CHAT_ACTUAL_CREDITS = 25

  class << self
    # Convert internal Actual Credits -> Customer-facing Credits (1:100).
    def to_customer_credits(actual_credits)
      (actual_credits.to_i / ACTUAL_CREDITS_PER_CUSTOMER_CREDIT.to_f).round(2)
    end

    # Convert Customer-facing Credits -> internal Actual Credits (100:1).
    def from_customer_credits(customer_credits)
      (customer_credits.to_f * ACTUAL_CREDITS_PER_CUSTOMER_CREDIT).round
    end

    # Free allowance granted to every new account, in ACTUAL credits.
    # `AppSetting.free_credits_amount` is stored in CUSTOMER credits (the same
    # number the landing page advertises) — convert ×100 here so a "100 free
    # credits" promise grants 10,000 actual credits. 0 when the promo is off.
    def initial_free_credits
      setting = AppSetting.current
      return 0 unless setting.free_credits_enabled?

      from_customer_credits(setting.free_credits_amount.to_i)
    end

    # Adds credits (signup grants, purchases, subscriptions, admin top-ups).
    def grant!(user:, amount:, source: nil, metadata: {})
      amount = amount.to_i
      raise ArgumentError, "grant amount must be positive" if amount <= 0

      balance = nil
      ActiveRecord::Base.transaction do
        User.where(id: user.id).update_all([ "credits = credits + ?", amount ])
        user.reload
        balance = user.credits
        CreditTransaction.create!(
          user_id: user.id,
          amount: amount,
          balance_after: balance,
          kind: "grant",
          source: source,
          metadata: metadata
        )
      end
      balance
    end

    # Deducts credits. Raises InsufficientCredits (nothing written) when the
    # balance cannot cover the spend.
    def spend!(user:, amount:, source: nil, metadata: {})
      amount = amount.to_i
      raise ArgumentError, "spend amount must be positive" if amount <= 0

      balance = nil
      ActiveRecord::Base.transaction do
        updated = User
                  .where(id: user.id)
                  .where("credits >= ?", amount)
                  .update_all([ "credits = credits - ?", amount ])
        raise InsufficientCredits if updated.to_i.zero?

        user.reload
        balance = user.credits
        CreditTransaction.create!(
          user_id: user.id,
          amount: -amount,
          balance_after: balance,
          kind: "spend",
          source: source,
          metadata: metadata
        )
      end
      balance
    end

    # Deducts up to `amount` without failing post-completion flows (e.g. if a
    # recording finished with slightly fewer remaining credits than exact usage).
    def spend_up_to!(user:, amount:, source:, metadata: {})
      amount = amount.to_i
      return true if user.nil? || amount <= 0

      spend!(user: user, amount: amount, source: source, metadata: metadata)
      true
    rescue InsufficientCredits
      user.reload
      remaining = user.credits.to_i
      return false if remaining <= 0

      spend!(
        user: user,
        amount: remaining,
        source: source,
        metadata: metadata.merge("requested_credits" => amount, "capped_to_balance" => true)
      )
      true
    rescue StandardError => e
      Rails.logger.warn("[CreditsService] spend_up_to! skipped (#{source}): #{e.message}")
      false
    end

    # Duration-based transcription deduction: ~240 Actual Credits per 60 minutes (4/min).
    def charge_transcription(user:, audio_seconds:, cost_usd: nil, metadata: {})
      return true if user.nil? || audio_seconds.to_f <= 0

      amount =
        if cost_usd.to_f.positive?
          actual_credits_from_usd(cost_usd)
        else
          [ (audio_seconds.to_f / 60.0 * TRANSCRIPTION_ACTUAL_CREDITS_PER_MINUTE).ceil, 1 ].max
        end

      spend_up_to!(
        user: user,
        amount: amount,
        source: "transcription",
        metadata: metadata.merge(
          "audio_seconds" => audio_seconds.to_f.round(2),
          "customer_credits" => to_customer_credits(amount)
        )
      )
    end

    # Token-based AI summary deduction (~80 Actual Credits for a standard 60-min meeting).
    def charge_summary(user:, prompt_tokens: 0, completion_tokens: 0, cost_usd: nil, metadata: {})
      return true if user.nil?

      amount = actual_credits_for_tokens(
        prompt_tokens: prompt_tokens,
        completion_tokens: completion_tokens,
        cost_usd: cost_usd,
        fallback_default: DEFAULT_SUMMARY_ACTUAL_CREDITS
      )

      spend_up_to!(
        user: user,
        amount: amount,
        source: "meeting_summary",
        metadata: metadata.merge(
          "prompt_tokens" => prompt_tokens.to_i,
          "completion_tokens" => completion_tokens.to_i,
          "cost_usd" => cost_usd&.to_f,
          "customer_credits" => to_customer_credits(amount)
        ).compact
      )
    end

    # Token-based AI chat deduction (~25 Actual Credits per Q&A; ~250 per 10 questions).
    def charge_chat(user:, prompt_tokens: 0, completion_tokens: 0, cost_usd: nil, metadata: {})
      return true if user.nil?

      amount = actual_credits_for_tokens(
        prompt_tokens: prompt_tokens,
        completion_tokens: completion_tokens,
        cost_usd: cost_usd,
        fallback_default: DEFAULT_CHAT_ACTUAL_CREDITS
      )

      spend_up_to!(
        user: user,
        amount: amount,
        source: "chat",
        metadata: metadata.merge(
          "prompt_tokens" => prompt_tokens.to_i,
          "completion_tokens" => completion_tokens.to_i,
          "cost_usd" => cost_usd&.to_f,
          "customer_credits" => to_customer_credits(amount)
        ).compact
      )
    end

    # Legacy pre-check helper: verifies the user has positive credits before
    # running an AI summary (actual token deduction happens in Ai::RunService).
    def charge_meeting_summary(user:, metadata: {})
      return false if user.nil?

      user.credits.to_i > 0
    end

    private

    def actual_credits_from_usd(cost_usd)
      [ (cost_usd.to_f * ACTUAL_CREDITS_PER_USD).ceil, 1 ].max
    end

    def actual_credits_for_tokens(prompt_tokens:, completion_tokens:, cost_usd:, fallback_default:)
      return actual_credits_from_usd(cost_usd) if cost_usd.to_f.positive?

      total = prompt_tokens.to_i + completion_tokens.to_i
      return fallback_default if total <= 0

      weighted = (prompt_tokens.to_i * 0.004) + (completion_tokens.to_i * 0.012)
      [ weighted.ceil, 1 ].max
    end
  end
end
