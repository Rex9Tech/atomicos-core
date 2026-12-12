# frozen_string_literal: true

require "administrate/base_dashboard"

class ContactDashboard < Administrate::BaseDashboard
  def display_resource(contact)
    return contact.resolved_display_name if contact.email.blank?

    "#{contact.resolved_display_name} (#{contact.email})"
  end

  ATTRIBUTE_TYPES = {
    id: Field::String,
    user: Field::BelongsTo.with_options(searchable: true, searchable_fields: %w[email username]),
    linked_user: Field::BelongsTo.with_options(class_name: "User", searchable: true, searchable_fields: %w[email username]),
    atom_contacts: Field::HasMany,
    atoms: Field::HasMany,
    email: Field::String.with_options(searchable: true),
    display_name: Field::String.with_options(searchable: true),
    last_met_at: Field::DateTime,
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
    email
    display_name
    user
    linked_user
    last_met_at
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    user
    linked_user
    email
    display_name
    last_met_at
    metadata
    atom_contacts
    atoms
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
    linked_user
    email
    display_name
    last_met_at
    metadata
    atom_contacts
    atoms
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
