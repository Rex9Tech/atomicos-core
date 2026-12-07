# frozen_string_literal: true

class CreateSettings < ActiveRecord::Migration[8.1]
  LEGACY_MAPPING = {
    "free_credits_enabled" => "credits.free_credits_enabled",
    "free_credits_amount" => "credits.free_credits_amount",
    "credits_per_usd" => "credits.credits_per_usd",
    "subscription_credits_rollover" => "credits.subscription_credits_rollover",
    "myanmyanpay_enabled" => "payment.myanmyanpay_enabled",
    "ios_store_url" => "store.ios_url",
    "android_store_url" => "store.android_url"
  }.freeze

  def up
    create_table :settings, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :key, null: false
      t.string :category, null: false
      t.string :label, null: false
      t.text :description, null: false
      t.string :value_type, null: false
      t.text :value
      t.text :default_value
      t.jsonb :allowed_values, null: false, default: []
      t.boolean :is_public, null: false, default: false

      t.datetime :discarded_at
      t.uuid :created_by_id
      t.uuid :updated_by_id
      t.uuid :discarded_by_id
      t.datetime :undiscarded_at
      t.uuid :undiscarded_by_id

      t.timestamps
    end

    add_index :settings, :key, unique: true
    add_index :settings, :category
    add_index :settings, :is_public
    add_index :settings, :discarded_at

    add_foreign_key :settings, :users, column: :created_by_id
    add_foreign_key :settings, :users, column: :updated_by_id
    add_foreign_key :settings, :users, column: :discarded_by_id
    add_foreign_key :settings, :users, column: :undiscarded_by_id

    Setting.reset_column_information
    SettingService.sync_defaults!

    migrate_legacy_app_settings! if table_exists?(:app_settings)
    drop_table :app_settings, if_exists: true
  end

  def down
    create_table :app_settings, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.boolean :free_credits_enabled, default: true, null: false
      t.decimal :free_credits_amount, precision: 14, scale: 4, default: "10.0", null: false
      t.decimal :credits_per_usd, precision: 14, scale: 4, default: "30.0", null: false
      t.string :ios_store_url
      t.string :android_store_url
      t.boolean :myanmyanpay_enabled, default: true, null: false
      t.boolean :feedback_reward_enabled, default: false, null: false
      t.decimal :feedback_reward_credits, precision: 14, scale: 4, default: "0.0", null: false
      t.boolean :subscription_credits_rollover, default: false, null: false
      t.uuid :created_by_id
      t.uuid :updated_by_id
      t.uuid :discarded_by_id
      t.uuid :undiscarded_by_id
      t.datetime :discarded_at
      t.datetime :undiscarded_at
      t.timestamps
    end

    drop_table :settings, if_exists: true
  end

  private

  def migrate_legacy_app_settings!
    row = select_one("SELECT * FROM app_settings ORDER BY created_at ASC LIMIT 1")
    return unless row

    LEGACY_MAPPING.each do |column, setting_key|
      next unless row.key?(column)

      setting = Setting.unscoped.find_by(key: setting_key)
      next unless setting

      raw = row[column]
      normalized = raw.nil? ? "" : raw.to_s
      setting.update_columns(value: normalized)
    end
  end
end
