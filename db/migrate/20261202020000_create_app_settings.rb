# frozen_string_literal: true

class CreateAppSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :app_settings, id: :uuid do |t|
      t.boolean :free_credits_enabled, null: false, default: true
      t.integer :free_credits_amount, null: false, default: 100
      t.string :ios_store_url
      t.string :android_store_url

      # Standard audit + soft-delete columns — ApplicationRecord includes
      # Discard::Model + Auditable for every model. Without these the
      # default `kept` scope breaks every AppSetting query.
      t.datetime :discarded_at, index: true
      t.datetime :undiscarded_at
      t.uuid :created_by_id, index: true
      t.uuid :updated_by_id, index: true
      t.uuid :discarded_by_id, index: true
      t.uuid :undiscarded_by_id, index: true

      t.timestamps
    end
  end
end
