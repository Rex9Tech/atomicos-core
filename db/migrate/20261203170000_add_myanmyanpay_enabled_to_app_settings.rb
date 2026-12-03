# frozen_string_literal: true

class AddMyanmyanpayEnabledToAppSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :app_settings, :myanmyanpay_enabled, :boolean, null: false, default: true
  end
end
