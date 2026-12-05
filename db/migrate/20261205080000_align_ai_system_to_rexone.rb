# frozen_string_literal: true

class AlignAiSystemToRexone < ActiveRecord::Migration[8.1]
  def up
    unless table_exists?(:ai_prices)
      create_table :ai_prices, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
        t.string :provider, null: false
        t.string :model, null: false
        t.string :currency, default: "usd", null: false
        t.decimal :input_cost_per_million, precision: 12, scale: 6, default: 0.0, null: false
        t.decimal :cached_cost_per_million, precision: 12, scale: 6, default: 0.0, null: false
        t.decimal :output_cost_per_million, precision: 12, scale: 6, default: 0.0, null: false
        t.datetime :discarded_at
        t.uuid :created_by_id
        t.uuid :updated_by_id
        t.uuid :discarded_by_id
        t.datetime :undiscarded_at
        t.uuid :undiscarded_by_id

        t.timestamps
      end

      add_index :ai_prices, %i[provider model], unique: true, where: "discarded_at IS NULL", name: "index_ai_prices_on_provider_and_model"
      add_index :ai_prices, :discarded_at
      add_foreign_key :ai_prices, :users, column: :created_by_id
      add_foreign_key :ai_prices, :users, column: :updated_by_id
      add_foreign_key :ai_prices, :users, column: :discarded_by_id
      add_foreign_key :ai_prices, :users, column: :undiscarded_by_id
    end

    if column_exists?(:ai_runs, :request_metadata) && !column_exists?(:ai_runs, :metadata)
      rename_column :ai_runs, :request_metadata, :metadata
    end

    if column_exists?(:ai_runs, :cost_usd) && !column_exists?(:ai_runs, :cost)
      rename_column :ai_runs, :cost_usd, :cost
    end

    if column_exists?(:ai_runs, :cost)
      execute <<~SQL.squish
        UPDATE ai_runs SET cost = 0.0 WHERE cost IS NULL
      SQL
      change_column :ai_runs, :cost, :decimal, precision: 12, scale: 6, default: 0.0, null: false
    else
      add_column :ai_runs, :cost, :decimal, precision: 12, scale: 6, default: 0.0, null: false
    end

    execute <<~SQL.squish
      UPDATE ai_profiles
      SET key = 'chat'
      WHERE key = 'chat_default'
        AND NOT EXISTS (SELECT 1 FROM ai_profiles WHERE key = 'chat')
    SQL
  end

  def down
    if column_exists?(:ai_runs, :cost) && !column_exists?(:ai_runs, :cost_usd)
      change_column :ai_runs, :cost, :decimal, precision: 12, scale: 6, default: nil, null: true
      rename_column :ai_runs, :cost, :cost_usd
    end

    if column_exists?(:ai_runs, :metadata) && !column_exists?(:ai_runs, :request_metadata)
      rename_column :ai_runs, :metadata, :request_metadata
    end

    drop_table :ai_prices if table_exists?(:ai_prices)
  end
end
