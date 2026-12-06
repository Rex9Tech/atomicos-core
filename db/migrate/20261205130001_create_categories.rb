# frozen_string_literal: true

class CreateCategories < ActiveRecord::Migration[8.1]
  def change
    create_table :categories, id: :uuid do |t|
      t.references :user, type: :uuid, foreign_key: true # Owner (nullable for system rows)
      t.string :name, null: false                         # Display name for the neuron/folder
      t.string :slug, null: false                         # URL-safe slug unique per user
      t.string :description                               # Optional short summary of the neuron
      t.integer :position, default: 0, null: false        # Custom sort order in user workspace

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

    add_index :categories, :discarded_at
    add_index :categories, :position
    add_index :categories, %i[user_id slug], unique: true

    # Links optional chat room scope to a single neuron per user.
    add_reference :chat_rooms, :category, type: :uuid, foreign_key: { on_delete: :nullify }
    add_index :chat_rooms,
              %i[user_id category_id],
              unique: true,
              where: "category_id IS NOT NULL AND discarded_at IS NULL",
              name: "index_chat_rooms_on_user_and_category_unique"
  end
end
