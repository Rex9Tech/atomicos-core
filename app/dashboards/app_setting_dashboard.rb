# frozen_string_literal: true

require "administrate/base_dashboard"

class AppSettingDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::String,
    free_credits_enabled: Field::Boolean,
    free_credits_amount: Field::Number,
    feedback_reward_enabled: Field::Boolean,
    feedback_reward_credits: Field::Number,
    credits_per_usd: Field::Number,
    subscription_credits_rollover: Field::Boolean,
    myanmyanpay_enabled: Field::Boolean,
    ios_store_url: Field::String,
    android_store_url: Field::String,
    created_by_id: Field::String,
    creator: Field::BelongsTo.with_options(class_name: "User"),
    updated_by_id: Field::String,
    updater: Field::BelongsTo.with_options(class_name: "User"),
    discarded_by_id: Field::String,
    discarder: Field::BelongsTo.with_options(class_name: "User"),
    undiscarded_by_id: Field::String,
    undiscarder: Field::BelongsTo.with_options(class_name: "User"),
    discarded_at: Field::DateTime,
    undiscarded_at: Field::DateTime,
    created_at: Field::DateTime,
    updated_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    free_credits_enabled
    free_credits_amount
    feedback_reward_enabled
    feedback_reward_credits
    credits_per_usd
    subscription_credits_rollover
    myanmyanpay_enabled
    updated_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    free_credits_enabled
    free_credits_amount
    feedback_reward_enabled
    feedback_reward_credits
    credits_per_usd
    subscription_credits_rollover
    myanmyanpay_enabled
    ios_store_url
    android_store_url
    created_by_id
    creator
    updated_by_id
    updater
    discarded_by_id
    discarder
    undiscarded_by_id
    undiscarder
    discarded_at
    undiscarded_at
    created_at
    updated_at
  ].freeze

  FORM_ATTRIBUTES = %i[
    free_credits_enabled
    free_credits_amount
    feedback_reward_enabled
    feedback_reward_credits
    credits_per_usd
    subscription_credits_rollover
    myanmyanpay_enabled
    ios_store_url
    android_store_url
    created_by_id
    creator
    updated_by_id
    updater
    discarded_by_id
    discarder
    undiscarded_by_id
    undiscarder
    discarded_at
    undiscarded_at
  ].freeze

  COLLECTION_FILTERS = {}.freeze

  def display_resource(_setting)
    "App Settings"
  end
end
