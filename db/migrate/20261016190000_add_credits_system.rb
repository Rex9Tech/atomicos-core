# frozen_string_literal: true

# Credits system: balances on users + products, plus an audit ledger
# (credit_transactions). Every existing user is backfilled with the initial
# free allowance (100 credits). New users are granted by User#after_create.
class AddCreditsSystem < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :credits, :decimal, precision: 14, scale: 4, default: 0, null: false, if_not_exists: true
    add_column :payment_products, :credits, :decimal, precision: 14, scale: 4, default: 0, null: false, if_not_exists: true

    create_table :credit_transactions, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, foreign_key: true, index: false # Account owner
      t.decimal :amount, precision: 14, scale: 4, null: false          # Credit delta (+ grant, - spend)
      t.decimal :balance_after, precision: 14, scale: 4, null: false   # Resulting balance snapshot after ledger entry
      t.string :kind, null: false             # Entry type: grant | spend
      t.string :source                        # Origin: signup | backfill | purchase:<id> | chat | meeting_summary | transcription
      t.jsonb :metadata, default: {}          # Typed CreditTransaction::Metadata (tokens, audio_seconds, cost_usd, ids)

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

    add_index :credit_transactions, :discarded_at
    add_index :credit_transactions, :kind
    add_index :credit_transactions, %i[user_id created_at]

    # Backfill: initial free allowance for every existing user (idempotent).
    execute <<~SQL
      UPDATE users SET credits = 100 WHERE credits = 0 OR credits IS NULL;
    SQL
    execute <<~SQL
      INSERT INTO credit_transactions (id, user_id, amount, balance_after, kind, source, metadata, created_at, updated_at)
      SELECT gen_random_uuid(), u.id, 100, u.credits, 'grant', 'backfill', '{}'::jsonb, now(), now()
      FROM users u
      WHERE u.credits = 100
        AND NOT EXISTS (SELECT 1 FROM credit_transactions ct WHERE ct.user_id = u.id);
    SQL
  end

  def down
    drop_table :credit_transactions, if_exists: true
    remove_column :users, :credits, if_exists: true
    remove_column :payment_products, :credits, if_exists: true
  end
end
