# frozen_string_literal: true

require "administrate/base_dashboard"

class RecordingDashboard < Administrate::BaseDashboard
  def display_resource(recording)
    "#{recording.title} (#{recording.status})"
  end

  ATTRIBUTE_TYPES = {
    id: Field::String,
    user: Field::BelongsTo.with_options(searchable: true, searchable_fields: %w[email username]),
    atom: Field::BelongsTo,
    transcripts: Field::HasMany.with_options(class_name: "Recording::Transcript"),
    title: Field::String.with_options(searchable: true),
    status: Field::String.with_options(searchable: true),
    duration_secs: Field::Number,
    started_at: Field::DateTime,
    ended_at: Field::DateTime,
    metadata: Field::String.with_options(searchable: false),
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
    title
    user
    atom
    status
    duration_secs
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    user
    atom
    title
    status
    duration_secs
    started_at
    ended_at
    metadata
    transcripts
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
    user
    atom
    title
    status
    duration_secs
    started_at
    ended_at
    metadata
    transcripts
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

  COLLECTION_FILTERS = {
    recording: ->(resources) { resources.where(status: RecordingConstants::Status::RECORDING) },
    processing: ->(resources) { resources.where(status: RecordingConstants::Status::PROCESSING) },
    completed: ->(resources) { resources.where(status: RecordingConstants::Status::COMPLETED) }
  }.freeze
end
