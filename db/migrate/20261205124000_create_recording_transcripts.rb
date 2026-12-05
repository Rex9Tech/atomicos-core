# frozen_string_literal: true

class CreateRecordingTranscripts < ActiveRecord::Migration[8.1]
  def up
    drop_table :recording_transcript_chunks, if_exists: true

    create_table :recording_transcripts, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.uuid :recording_id, null: false
      t.uuid :atom_id
      t.integer :sequence_index, null: false
      t.float :started_at_secs
      t.float :ended_at_secs
      t.jsonb :segments, default: [], null: false
      t.text :text, default: "", null: false
      t.integer :char_count, default: 0, null: false
      t.datetime :discarded_at
      t.uuid :created_by_id
      t.uuid :updated_by_id
      t.uuid :discarded_by_id
      t.datetime :undiscarded_at
      t.uuid :undiscarded_by_id

      t.timestamps
    end

    add_index :recording_transcripts,
              %i[recording_id sequence_index],
              unique: true,
              where: "discarded_at IS NULL",
              name: "index_recording_transcripts_on_recording_and_sequence"
    add_index :recording_transcripts, :atom_id
    add_index :recording_transcripts, :discarded_at

    add_foreign_key :recording_transcripts, :recordings
    add_foreign_key :recording_transcripts, :atoms
    add_foreign_key :recording_transcripts, :users, column: :created_by_id
    add_foreign_key :recording_transcripts, :users, column: :updated_by_id
    add_foreign_key :recording_transcripts, :users, column: :discarded_by_id
    add_foreign_key :recording_transcripts, :users, column: :undiscarded_by_id
  end

  def down
    drop_table :recording_transcripts, if_exists: true
  end
end
