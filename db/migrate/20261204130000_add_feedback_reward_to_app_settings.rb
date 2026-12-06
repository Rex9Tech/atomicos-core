# frozen_string_literal: true

class AddFeedbackRewardToAppSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :app_settings, :feedback_reward_enabled, :boolean, null: false, default: false
    add_column :app_settings, :feedback_reward_credits, :decimal, precision: 14, scale: 4, null: false, default: 0
  end
end
