# frozen_string_literal: true

# db/migrate/20261206180000_add_subscription_credits_rollover_to_app_settings.rb
class AddSubscriptionCreditsRolloverToAppSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :app_settings, :subscription_credits_rollover, :boolean, default: false, null: false
  end
end
