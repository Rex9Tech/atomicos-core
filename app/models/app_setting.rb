# frozen_string_literal: true

# app/models/app_setting.rb
#
# Singleton application-level settings controllable by admins from both Core
# Admin (/admin/app_settings) and the Web Admin portal.
class AppSetting < ApplicationRecord
  DEFAULT_FEEDBACK_REWARD_CREDITS = 50

  validates :free_credits_amount,
            numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :feedback_reward_credits,
            numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  def self.current
    return default_instance unless table_exists?

    first || create!(
      free_credits_enabled: true,
      free_credits_amount: default_free_credits_amount,
      feedback_reward_enabled: true,
      feedback_reward_credits: DEFAULT_FEEDBACK_REWARD_CREDITS,
      myanmyanpay_enabled: true
    )
  rescue ActiveRecord::NoDatabaseError, ActiveRecord::StatementInvalid
    default_instance
  end

  def self.default_free_credits_amount
    AppConfig::FREE_USER_CREDITS.to_i
  end

  def self.default_instance
    new(
      free_credits_enabled: true,
      free_credits_amount: default_free_credits_amount,
      feedback_reward_enabled: true,
      feedback_reward_credits: DEFAULT_FEEDBACK_REWARD_CREDITS,
      myanmyanpay_enabled: true
    )
  end

  def public_payload
    {
      free_credits_enabled: free_credits_enabled?,
      free_credits_amount: free_credits_enabled? ? free_credits_amount.to_i : 0,
      configured_free_credits_amount: free_credits_amount.to_i,
      feedback_reward_enabled: feedback_reward_enabled?,
      feedback_reward_credits: feedback_reward_enabled? ? feedback_reward_credits.to_i : 0,
      configured_feedback_reward_credits: feedback_reward_credits.to_i,
      myanmyanpay_enabled: myanmyanpay_enabled?,
      ios_store_url: ios_store_url.to_s.strip.presence,
      android_store_url: android_store_url.to_s.strip.presence
    }
  end

  def admin_payload
    {
      id: id,
      free_credits_enabled: free_credits_enabled?,
      free_credits_amount: free_credits_amount.to_i,
      feedback_reward_enabled: feedback_reward_enabled?,
      feedback_reward_credits: feedback_reward_credits.to_i,
      myanmyanpay_enabled: myanmyanpay_enabled?,
      ios_store_url: ios_store_url.to_s.strip.presence,
      android_store_url: android_store_url.to_s.strip.presence,
      updated_at: updated_at
    }
  end
end
