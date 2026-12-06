# frozen_string_literal: true

class CreateAppSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :app_settings, id: :uuid do |t|
      t.boolean :free_credits_enabled, null: false, default: true # Enable welcome credit grant on signup
      t.decimal :free_credits_amount, precision: 14, scale: 4, null: false, default: 10 # Welcome credit allowance granted
      t.decimal :credits_per_usd, precision: 14, scale: 4, null: false, default: 30 # Credits per $1 USD provider API cost
      t.string :ios_store_url                                     # App Store download link
      t.string :android_store_url                                 # Google Play Store download link

      # ===== AUDIT =====
      t.references :created_by,
                   type: :uuid,
                   foreign_key: { to_table: :users }

      t.references :updated_by,
                   type: :uuid,
                   foreign_key: { to_table: :users }

      t.references :discarded_by,
                   type: :uuid,
                   foreign_key: { to_table: :users }

      t.references :undiscarded_by,
                   type: :uuid,
                   foreign_key: { to_table: :users }

      # ===== SOFT DELETE =====
      t.datetime :discarded_at
      t.datetime :undiscarded_at

      t.timestamps
    end

    add_index :app_settings, :discarded_at
  end
end
