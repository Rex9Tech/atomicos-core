# frozen_string_literal: true

require "administrate/base_dashboard"

class AtomDashboard < Administrate::BaseDashboard
  def display_resource(atom)
    "#{atom.title} (#{atom.source})"
  end

  ATTRIBUTE_TYPES = {
    id: Field::String,
    user: Field::BelongsTo.with_options(searchable: true, searchable_fields: %w[email username]),
    category: Field::BelongsTo.with_options(searchable: true, searchable_fields: %w[name slug]),
    room: Field::BelongsTo.with_options(class_name: "Chat::Room"),
    recording: Field::HasOne,
    transcripts: Field::HasMany.with_options(class_name: "Recording::Transcript"),
    assets: Field::HasMany,
    atom_contacts: Field::HasMany,
    contacts: Field::HasMany,
    title: Field::String.with_options(searchable: true),
    source: Field::String.with_options(searchable: true),
    status: Field::String.with_options(searchable: true),
    recording_status: Field::String.with_options(searchable: false),
    duration_secs: Field::Number,
    participants_count: Field::Number,
    meeting_started_at: Field::DateTime,
    meeting_ended_at: Field::DateTime,
    keywords: Field::String.with_options(searchable: false),
    entities: Field::String.with_options(searchable: false),
    note: Field::Text.with_options(searchable: true),
    summary_blocks: Field::String.with_options(searchable: false),
    transcript_segments: Field::String.with_options(searchable: false),
    metadata: Field::String.with_options(searchable: false),
    search_vector: Field::String.with_options(searchable: false),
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
    category
    source
    status
    duration_secs
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    user
    category
    room
    recording
    transcripts
    assets
    atom_contacts
    contacts
    title
    source
    status
    recording_status
    duration_secs
    participants_count
    meeting_started_at
    meeting_ended_at
    keywords
    entities
    note
    summary_blocks
    transcript_segments
    metadata
    search_vector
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
    category
    room
    recording
    transcripts
    assets
    atom_contacts
    contacts
    title
    source
    status
    recording_status
    duration_secs
    participants_count
    meeting_started_at
    meeting_ended_at
    keywords
    entities
    note
    summary_blocks
    transcript_segments
    metadata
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
    processing: ->(resources) { resources.where(status: AtomConstants::Status::PROCESSING) },
    completed: ->(resources) { resources.where(status: AtomConstants::Status::COMPLETED) },
    failed: ->(resources) { resources.where(status: AtomConstants::Status::FAILED) },
    meeting: ->(resources) { resources.where(source: AtomConstants::Source::MEETING) }
  }.freeze
end
