# frozen_string_literal: true

require "administrate/base_dashboard"

class Recording::TranscriptDashboard < Administrate::BaseDashboard
  def display_resource(transcript)
    "Slice ##{transcript.sequence_index} (#{transcript.char_count} chars)"
  end

  ATTRIBUTE_TYPES = {
    id: Field::String,
    recording: Field::BelongsTo,
    atom: Field::BelongsTo,
    sequence_index: Field::Number,
    char_count: Field::Number,
    started_at_secs: Field::Number,
    ended_at_secs: Field::Number,
    text: Field::Text.with_options(searchable: true),
    segments: Field::String.with_options(searchable: false),
    created_by_id: Field::String,
    creator: Field::BelongsTo.with_options(class_name: "User"),
    updated_by_id: Field::String,
    updater: Field::BelongsTo.with_options(class_name: "User"),
    discarded_by_id: Field::String,
    discarder: Field::BelongsTo.with_options(class_name: "User"),
    undiscarded_by_id: Field::String,
    undiscarder: Field::BelongsTo.with_options(class_name: "User"),
    discarded_at: Field::DateTime,
    undiscarded_at: Field::DateTime,
    created_at: Field::DateTime,
    updated_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    recording
    atom
    sequence_index
    char_count
    started_at_secs
    ended_at_secs
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    recording
    atom
    sequence_index
    char_count
    started_at_secs
    ended_at_secs
    text
    segments
    created_by_id
    creator
    updated_by_id
    updater
    discarded_by_id
    discarder
    undiscarded_by_id
    undiscarder
    discarded_at
    undiscarded_at
    created_at
    updated_at
  ].freeze

  FORM_ATTRIBUTES = %i[
    recording
    atom
    sequence_index
    char_count
    started_at_secs
    ended_at_secs
    text
    segments
    created_by_id
    creator
    updated_by_id
    updater
    discarded_by_id
    discarder
    undiscarded_by_id
    undiscarder
    discarded_at
    undiscarded_at
  ].freeze
end
