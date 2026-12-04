# frozen_string_literal: true

class AddFeedbackRewardToAppSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :app_settings, :feedback_reward_enabled, :boolean, null: false, default: true
    add_column :app_settings, :feedback_reward_credits, :integer, null: false, default: 50
  end
end
