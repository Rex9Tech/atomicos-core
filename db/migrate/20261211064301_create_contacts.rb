class CreateContacts < ActiveRecord::Migration[8.1]
  def change
    create_table :contacts, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :linked_user, type: :uuid, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :email, null: false
      t.string :display_name
      t.datetime :last_met_at
      t.jsonb :metadata, null: false, default: {}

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

    add_index :contacts, :discarded_at
    add_index :contacts, [ :user_id, :email ], unique: true
    add_index :contacts, :email
    add_index :contacts, [ :user_id, :last_met_at ]
  end
end
