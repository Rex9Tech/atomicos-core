# frozen_string_literal: true

class CreateAtoms < ActiveRecord::Migration[8.1]
  def up
    create_table :atoms, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, foreign_key: true # Owning user
      t.references :category, type: :uuid, foreign_key: { on_delete: :nullify } # Optional neuron grouping
      t.references :room, type: :uuid, foreign_key: { to_table: :chat_rooms }   # Linked Ask AI room
      t.string :title, null: false                        # Concise atom headline
      t.string :source, default: "note", null: false      # Origin: note, url, asset, share, meeting
      t.string :status, default: "draft", null: false     # AI lifecycle: draft, processing, completed, failed
      t.integer :duration_secs                            # Audio/meeting length in seconds
      t.integer :participants_count                       # Distinct speaker count detected
      t.jsonb :summary_blocks, default: []                # Structured markdown summary sections
      t.jsonb :transcript_segments, default: []           # Speaker-attributed transcript turns
      t.text :note                                        # User-authored note body
      t.string :recording_status                          # Mirror of linked recording state
      t.jsonb :metadata, default: {}                      # Processing flags, device timezone, suggested speakers & reminders
      t.datetime :meeting_started_at                      # When the meeting started (UTC)
      t.datetime :meeting_ended_at                        # When the meeting ended (UTC)
      t.string :keywords, default: [], null: false, array: true # Extracted topics for fast recall
      t.jsonb :entities, default: {}, null: false         # Extracted people, organizations & projects
      t.tsvector :search_vector                           # Weighted full-text index updated by trigger
      t.string :share_token                               # Public read-only share token
      t.datetime :shared_at                               # When public sharing was enabled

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

    add_index :atoms, :discarded_at
    add_index :atoms, :status
    add_index :atoms, %i[user_id created_at]
    add_index :atoms, :keywords, using: :gin
    add_index :atoms, :entities, using: :gin
    add_index :atoms, :search_vector, using: :gin
    add_index :atoms, :share_token, unique: true

    execute <<~SQL.squish
      CREATE OR REPLACE FUNCTION atoms_search_vector_update() RETURNS trigger AS $$
      BEGIN
        NEW.search_vector :=
          setweight(to_tsvector('simple', coalesce(NEW.title, '')), 'A') ||
          setweight(to_tsvector('simple', array_to_string(NEW.keywords, ' ')), 'A') ||
          setweight(to_tsvector('simple', coalesce(NEW.entities::text, '')), 'B') ||
          setweight(to_tsvector('simple', coalesce(NEW.note, '')), 'B') ||
          setweight(to_tsvector('simple', coalesce(NEW.summary_blocks::text, '')), 'C');
        RETURN NEW;
      END
      $$ LANGUAGE plpgsql;

      CREATE TRIGGER atoms_search_vector_trigger
      BEFORE INSERT OR UPDATE ON atoms
      FOR EACH ROW EXECUTE FUNCTION atoms_search_vector_update();
    SQL
  end

  def down
    execute <<~SQL.squish
      DROP TRIGGER IF EXISTS atoms_search_vector_trigger ON atoms;
      DROP FUNCTION IF EXISTS atoms_search_vector_update();
    SQL

    drop_table :atoms
  end
end
