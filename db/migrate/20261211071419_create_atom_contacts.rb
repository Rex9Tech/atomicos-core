class CreateAtomContacts < ActiveRecord::Migration[8.1]
  def change
    create_table :atom_contacts, id: :uuid do |t|
      t.references :atom, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :contact, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.string :source, null: false, default: "calendar"
      t.string :rsvp_status
      t.string :speaker_label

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

    add_index :atom_contacts, :discarded_at
    add_index :atom_contacts, [ :atom_id, :contact_id ], unique: true
    add_index :atom_contacts, [ :contact_id, :created_at ]
  end
end
