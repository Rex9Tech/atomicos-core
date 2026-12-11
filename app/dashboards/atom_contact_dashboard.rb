# frozen_string_literal: true

require "administrate/base_dashboard"

class AtomContactDashboard < Administrate::BaseDashboard
  def display_resource(atom_contact)
    atom_title = atom_contact.atom&.title.presence || atom_contact.atom_id
    contact_email = atom_contact.contact&.email.presence || atom_contact.contact_id
    "#{atom_title} / #{contact_email}"
  end

  ATTRIBUTE_TYPES = {
    id: Field::String,
    atom: Field::BelongsTo.with_options(searchable: true, searchable_fields: %w[title]),
    contact: Field::BelongsTo.with_options(searchable: true, searchable_fields: %w[email display_name]),
    source: Field::Select.with_options(collection: ContactConstants::Source::ALL),
    rsvp_status: Field::Select.with_options(collection: [ nil ] + ContactConstants::RsvpStatus::ALL),
    speaker_label: Field::String.with_options(searchable: true),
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
    atom
    contact
    source
    rsvp_status
    speaker_label
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    atom
    contact
    source
    rsvp_status
    speaker_label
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
    atom
    contact
    source
    rsvp_status
    speaker_label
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
