# frozen_string_literal: true

require "bigdecimal"

# app/services/credits_service.rb
#
# Single unified decimal credit ledger for AtomicOS (no dual actual/customer scale).
# Balances live on users.credits (numeric/decimal(14,4)); every grant or spend is
# recorded in credit_transactions with full token, audio duration, and USD cost
# attribution inside CreditTransaction::Metadata.
#
# Scale (`CreditConstants::Pricing`):
# - $0.20 API allowance = 6 credits ($1.00 = 30 credits, $20.00 = 600 credits)
# - Monthly plan ($25/mo) = 480 credits (~4,800 mins / 80 hrs)
# - Yearly plan ($240/yr) = 5,760 credits (12 x 480/mo)
# - Meeting consumption charges by real provider USD cost (tokens for AI + duration
#   for live audio), while chat charges purely by input/output tokens.
class CreditsService
  class InsufficientCredits < StandardError; end

  class << self
    def round_credits(value)
      BigDecimal(value.to_s.presence || "0").round(CreditConstants::Pricing::PRECISION)
    end

    # Free allowance granted to every new account from credits.free_credits_amount setting.
    def initial_free_credits
      return BigDecimal("0") unless SettingService.get(SettingConstants::Keys::CREDITS_FREE_CREDITS_ENABLED)

      round_credits(SettingService.get(SettingConstants::Keys::CREDITS_FREE_CREDITS_AMOUNT))
    end

    def sufficient_credits?(user)
      return false if user.nil?

      round_credits(user.credits).positive?
    end

    # Adds credits (signup grants, purchases, subscriptions, feedback rewards, admin top-ups).
    def grant!(user:, amount:, source: nil, metadata: {})
      delta = round_credits(amount)
      raise ArgumentError, "grant amount must be positive" if delta <= 0

      balance = nil
      ActiveRecord::Base.transaction do
        User.where(id: user.id).update_all([ "credits = credits + ?", delta ])
        user.reload
        balance = round_credits(user.credits)
        CreditTransaction.create!(
          user_id: user.id,
          amount: delta,
          balance_after: balance,
          kind: CreditConstants::Kind::GRANT,
          source: source,
          metadata: metadata
        )
      end
      balance
    end

    # Applies a recurring subscription period's credit allowance idempotently.
    # Reset mode (`subscription_credits_rollover == false`, the default) clears any
    # remaining balance at period start before granting the new allowance; rollover mode
    # (`subscription_credits_rollover == true`) adds the allowance on top of unused credits.
    def apply_subscription_allowance!(user:, product:, source:, rollover: nil, metadata: {})
      allowance = round_credits(product&.credits)
      return round_credits(user&.credits) unless user.present? && allowance.positive?

      should_rollover = rollover.nil? ? SettingService.get(SettingConstants::Keys::CREDITS_SUBSCRIPTION_CREDITS_ROLLOVER) : rollover
      balance = nil

      ActiveRecord::Base.transaction do
        user.with_lock do
          if CreditTransaction.exists?(user_id: user.id, kind: CreditConstants::Kind::GRANT, source: source)
            return round_credits(user.credits)
          end

          unless should_rollover
            current = round_credits(user.credits)
            if current.positive?
              User.where(id: user.id).update_all(credits: 0)
              CreditTransaction.create!(
                user_id: user.id,
                amount: -current,
                balance_after: BigDecimal("0"),
                kind: CreditConstants::Kind::SPEND,
                source: CreditConstants::Source::SUBSCRIPTION_RESET,
                metadata: metadata.merge("note" => "Subscription period credit reset")
              )
            end
          end

          User.where(id: user.id).update_all([ "credits = credits + ?", allowance ])
          user.reload
          balance = round_credits(user.credits)
          CreditTransaction.create!(
            user_id: user.id,
            amount: allowance,
            balance_after: balance,
            kind: CreditConstants::Kind::GRANT,
            source: source,
            metadata: metadata
          )
        end
      end

      balance
    end

    # Deducts credits atomically. Raises InsufficientCredits (nothing written) when
    # the user's balance cannot cover the spend.
    def spend!(user:, amount:, source: nil, metadata: {})
      delta = round_credits(amount)
      raise ArgumentError, "spend amount must be positive" if delta <= 0

      balance = nil
      ActiveRecord::Base.transaction do
        updated = User
                  .where(id: user.id)
                  .where("credits >= ?", delta)
                  .update_all([ "credits = credits - ?", delta ])
        raise InsufficientCredits if updated.to_i.zero?

        user.reload
        balance = round_credits(user.credits)
        CreditTransaction.create!(
          user_id: user.id,
          amount: -delta,
          balance_after: balance,
          kind: CreditConstants::Kind::SPEND,
          source: source,
          metadata: metadata
        )
      end
      balance
    end

    # Deducts up to `amount` without breaking completed async flows when remaining
    # balance is slightly below exact post-run usage.
    def spend_up_to!(user:, amount:, source:, metadata: {})
      delta = round_credits(amount)
      return true if user.nil? || delta <= 0

      spend!(user: user, amount: delta, source: source, metadata: metadata)
      true
    rescue InsufficientCredits
      user.reload
      remaining = round_credits(user.credits)
      return false if remaining <= 0

      spend!(
        user: user,
        amount: remaining,
        source: source,
        metadata: metadata.merge(
          "requested_credits" => delta.to_f,
          "capped_to_balance" => true
        )
      )
      true
    rescue StandardError => e
      Rails.logger.warn("[CreditsService] spend_up_to! skipped (#{source}): #{e.message}")
      false
    end

    # Duration/provider-cost transcription deduction (meetings & audio uploads).
    def charge_transcription(user:, audio_seconds:, cost_usd: nil, metadata: {})
      return true if user.nil? || audio_seconds.to_f <= 0

      amount =
        if cost_usd.to_f.positive?
          credits_from_usd(cost_usd)
        else
          fallback = (audio_seconds.to_d / 60) * CreditConstants::Pricing::TRANSCRIPTION_CREDITS_PER_MIN
          [ round_credits(fallback), CreditConstants::Pricing::MIN_CHARGE_CREDITS ].max
        end

      spend_up_to!(
        user: user,
        amount: amount,
        source: CreditConstants::Source::TRANSCRIPTION,
        metadata: metadata.merge(
          "audio_seconds" => audio_seconds.to_f.round(2),
          "cost_usd" => cost_usd&.to_d&.round(AiConstants::Pricing::DECIMAL_PRECISION)
        ).compact
      )
    end

    # Token-based AI summary deduction.
    def charge_summary(user:, prompt_tokens: 0, completion_tokens: 0, cost_usd: nil, metadata: {})
      return true if user.nil?

      amount = credits_for_tokens(
        prompt_tokens: prompt_tokens,
        completion_tokens: completion_tokens,
        cost_usd: cost_usd,
        fallback_default: CreditConstants::Pricing::DEFAULT_SUMMARY_CREDITS
      )

      spend_up_to!(
        user: user,
        amount: amount,
        source: CreditConstants::Source::MEETING_SUMMARY,
        metadata: metadata.merge(
          "prompt_tokens" => prompt_tokens.to_i,
          "completion_tokens" => completion_tokens.to_i,
          "cost_usd" => cost_usd&.to_d&.round(AiConstants::Pricing::DECIMAL_PRECISION)
        ).compact
      )
    end

    # Token-based AI chat deduction (no meeting time involved).
    def charge_chat(user:, prompt_tokens: 0, completion_tokens: 0, cost_usd: nil, metadata: {})
      return true if user.nil?

      amount = credits_for_tokens(
        prompt_tokens: prompt_tokens,
        completion_tokens: completion_tokens,
        cost_usd: cost_usd,
        fallback_default: CreditConstants::Pricing::DEFAULT_CHAT_CREDITS
      )

      spend_up_to!(
        user: user,
        amount: amount,
        source: CreditConstants::Source::CHAT,
        metadata: metadata.merge(
          "prompt_tokens" => prompt_tokens.to_i,
          "completion_tokens" => completion_tokens.to_i,
          "cost_usd" => cost_usd&.to_d&.round(AiConstants::Pricing::DECIMAL_PRECISION)
        ).compact
      )
    end

    # Speaker diarization deduction (token cost when available, else duration fallback).
    def charge_diarization(user:, audio_seconds: nil, prompt_tokens: 0, completion_tokens: 0, cost_usd: nil, metadata: {})
      return true if user.nil?

      amount =
        if cost_usd.to_f.positive?
          credits_from_usd(cost_usd)
        elsif prompt_tokens.to_i.positive? || completion_tokens.to_i.positive?
          credits_for_tokens(
            prompt_tokens: prompt_tokens,
            completion_tokens: completion_tokens,
            cost_usd: nil,
            fallback_default: CreditConstants::Pricing::MIN_CHARGE_CREDITS
          )
        elsif audio_seconds.to_f.positive?
          fallback = (audio_seconds.to_d / 60) * CreditConstants::Pricing::TRANSCRIPTION_CREDITS_PER_MIN
          [ round_credits(fallback), CreditConstants::Pricing::MIN_CHARGE_CREDITS ].max
        else
          return true
        end

      spend_up_to!(
        user: user,
        amount: amount,
        source: CreditConstants::Source::DIARIZATION,
        metadata: metadata.merge(
          "audio_seconds" => audio_seconds&.to_f&.round(2),
          "prompt_tokens" => prompt_tokens.to_i,
          "completion_tokens" => completion_tokens.to_i,
          "cost_usd" => cost_usd&.to_d&.round(AiConstants::Pricing::DECIMAL_PRECISION)
        ).compact
      )
    end

    # Document/image OCR token deduction.
    def charge_ocr(user:, prompt_tokens: 0, completion_tokens: 0, cost_usd: nil, metadata: {})
      return true if user.nil?

      amount = credits_for_tokens(
        prompt_tokens: prompt_tokens,
        completion_tokens: completion_tokens,
        cost_usd: cost_usd,
        fallback_default: CreditConstants::Pricing::MIN_CHARGE_CREDITS
      )

      spend_up_to!(
        user: user,
        amount: amount,
        source: CreditConstants::Source::OCR,
        metadata: metadata.merge(
          "prompt_tokens" => prompt_tokens.to_i,
          "completion_tokens" => completion_tokens.to_i,
          "cost_usd" => cost_usd&.to_d&.round(AiConstants::Pricing::DECIMAL_PRECISION)
        ).compact
      )
    end

    # Character-based Neural TTS deduction.
    def charge_tts(user:, characters:, cost_usd: nil, metadata: {})
      return true if user.nil? || characters.to_i <= 0

      effective_cost = cost_usd.to_f.positive? ? cost_usd.to_d : Ai::CostCalculator.calculate_tts(provider: AiConstants::Provider::AZURE, characters: characters).to_d
      return true unless effective_cost.positive?

      spend_up_to!(
        user: user,
        amount: credits_from_usd(effective_cost),
        source: CreditConstants::Source::TTS,
        metadata: metadata.merge(
          "characters" => characters.to_i,
          "cost_usd" => effective_cost.round(AiConstants::Pricing::DECIMAL_PRECISION)
        ).compact
      )
    end

    def credits_per_usd
      configured = BigDecimal(SettingService.get(SettingConstants::Keys::CREDITS_CREDITS_PER_USD).to_s)
      configured.positive? ? configured : CreditConstants::Pricing::CREDITS_PER_USD
    end

    def credits_from_usd(cost_usd)
      raw = cost_usd.to_d * credits_per_usd
      [ round_credits(raw), CreditConstants::Pricing::MIN_CHARGE_CREDITS ].max
    end

    private

    def credits_for_tokens(prompt_tokens:, completion_tokens:, cost_usd:, fallback_default:)
      return credits_from_usd(cost_usd) if cost_usd.to_f.positive?

      total = prompt_tokens.to_i + completion_tokens.to_i
      return fallback_default if total <= 0

      weighted = (prompt_tokens.to_d * BigDecimal("0.0000225")) + (completion_tokens.to_d * BigDecimal("0.0001125"))
      [ round_credits(weighted), CreditConstants::Pricing::MIN_CHARGE_CREDITS ].max
    end
  end
end
