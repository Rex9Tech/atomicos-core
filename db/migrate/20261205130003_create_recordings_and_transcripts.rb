# frozen_string_literal: true

class CreateRecordingsAndTranscripts < ActiveRecord::Migration[8.1]
  def change
    create_table :recordings, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, foreign_key: true # Owning user
      t.references :atom, type: :uuid, foreign_key: true              # Finalized knowledge atom
      t.string :title, null: false                                    # Session title before AI summary
      t.string :status, default: "recording", null: false             # Lifecycle: recording, paused, processing, completed
      t.integer :duration_secs                                        # Captured recording duration in seconds
      t.datetime :started_at                                          # Session start timestamp (UTC)
      t.datetime :ended_at                                            # Session finish timestamp (UTC)
      t.jsonb :metadata, default: {}                                  # Auxiliary session state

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

    add_index :recordings, :discarded_at
    add_index :recordings, :status
    add_index :recordings, %i[user_id created_at]

    create_table :recording_transcripts, id: :uuid do |t|
      t.references :recording, type: :uuid, null: false, foreign_key: true # Parent recording session
      t.references :atom, type: :uuid, foreign_key: true                   # Linked finalized atom
      t.integer :sequence_index, null: false                               # Zero-based ordered slice index
      t.float :started_at_secs                                             # Slice start offset in seconds
      t.float :ended_at_secs                                               # Slice end offset in seconds
      t.jsonb :segments, default: [], null: false                          # Diarized speaker turns JSON array
      t.text :text, default: "", null: false                               # Flattened plain-text transcript
      t.integer :char_count, default: 0, null: false                       # Precomputed character length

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

    add_index :recording_transcripts, :discarded_at
    add_index :recording_transcripts,
              %i[recording_id sequence_index],
              name: "index_recording_transcripts_on_recording_and_sequence",
              unique: true,
              where: "discarded_at IS NULL"
  end
end
