# frozen_string_literal: true

# app/models/app_setting.rb
#
# Singleton application-level settings controllable by admins from both Core
# Admin (/admin/app_settings) and the Web Admin portal.
class AppSetting < ApplicationRecord
  DEFAULT_FREE_CREDITS_AMOUNT = 10
  DEFAULT_FEEDBACK_REWARD_CREDITS = 0

  validates :free_credits_amount,
            numericality: { greater_than_or_equal_to: 0 }
  validates :feedback_reward_credits,
            numericality: { greater_than_or_equal_to: 0 }
  validates :credits_per_usd,
            numericality: { greater_than: 0 }

  def self.current
    return default_instance unless table_exists?

    first || create!(
      free_credits_enabled: true,
      free_credits_amount: default_free_credits_amount,
      feedback_reward_enabled: false,
      feedback_reward_credits: DEFAULT_FEEDBACK_REWARD_CREDITS,
      credits_per_usd: CreditConstants::Pricing::CREDITS_PER_USD,
      subscription_credits_rollover: false,
      myanmyanpay_enabled: true
    )
  rescue ActiveRecord::NoDatabaseError, ActiveRecord::StatementInvalid
    default_instance
  end

  def self.default_free_credits_amount
    DEFAULT_FREE_CREDITS_AMOUNT
  end

  def self.default_instance
    new(
      free_credits_enabled: true,
      free_credits_amount: default_free_credits_amount,
      feedback_reward_enabled: false,
      feedback_reward_credits: DEFAULT_FEEDBACK_REWARD_CREDITS,
      credits_per_usd: CreditConstants::Pricing::CREDITS_PER_USD,
      subscription_credits_rollover: false,
      myanmyanpay_enabled: true
    )
  end

  def public_payload
    {
      free_credits_enabled: free_credits_enabled?,
      free_credits_amount: free_credits_enabled? ? free_credits_amount.to_f.round(CreditConstants::Pricing::PRECISION) : 0,
      configured_free_credits_amount: free_credits_amount.to_f.round(CreditConstants::Pricing::PRECISION),
      feedback_reward_enabled: feedback_reward_enabled?,
      feedback_reward_credits: feedback_reward_enabled? ? feedback_reward_credits.to_f.round(CreditConstants::Pricing::PRECISION) : 0,
      configured_feedback_reward_credits: feedback_reward_credits.to_f.round(CreditConstants::Pricing::PRECISION),
      subscription_credits_rollover: subscription_credits_rollover?,
      myanmyanpay_enabled: myanmyanpay_enabled?,
      ios_store_url: ios_store_url.to_s.strip.presence,
      android_store_url: android_store_url.to_s.strip.presence
    }
  end

  def admin_payload
    {
      id: id,
      free_credits_enabled: free_credits_enabled?,
      free_credits_amount: free_credits_amount.to_f.round(CreditConstants::Pricing::PRECISION),
      feedback_reward_enabled: feedback_reward_enabled?,
      feedback_reward_credits: feedback_reward_credits.to_f.round(CreditConstants::Pricing::PRECISION),
      credits_per_usd: credits_per_usd.to_f.round(CreditConstants::Pricing::PRECISION),
      subscription_credits_rollover: subscription_credits_rollover?,
      myanmyanpay_enabled: myanmyanpay_enabled?,
      ios_store_url: ios_store_url.to_s.strip.presence,
      android_store_url: android_store_url.to_s.strip.presence,
      updated_at: updated_at
    }
  end
end
