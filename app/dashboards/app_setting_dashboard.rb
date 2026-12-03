# frozen_string_literal: true

require "administrate/base_dashboard"

class AppSettingDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::String,
    free_credits_enabled: Field::Boolean,
    free_credits_amount: Field::Number,
    myanmyanpay_enabled: Field::Boolean,
    ios_store_url: Field::String,
    android_store_url: Field::String,
    created_at: Field::DateTime,
    updated_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    free_credits_enabled
    free_credits_amount
    myanmyanpay_enabled
    ios_store_url
    android_store_url
    updated_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    free_credits_enabled
    free_credits_amount
    myanmyanpay_enabled
    ios_store_url
    android_store_url
    created_at
    updated_at
  ].freeze

  FORM_ATTRIBUTES = %i[
    free_credits_enabled
    free_credits_amount
    myanmyanpay_enabled
    ios_store_url
    android_store_url
  ].freeze

  COLLECTION_FILTERS = {}.freeze

  def display_resource(_setting)
    "App Settings"
  end
end
