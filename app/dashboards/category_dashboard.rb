# frozen_string_literal: true

require "administrate/base_dashboard"

class CategoryDashboard < Administrate::BaseDashboard
  def display_resource(category)
    category.name
  end

  ATTRIBUTE_TYPES = {
    id: Field::String,
    user: Field::BelongsTo.with_options(searchable: true, searchable_fields: %w[email username]),
    atoms: Field::HasMany,
    name: Field::String.with_options(searchable: true),
    slug: Field::String.with_options(searchable: true),
    description: Field::Text.with_options(searchable: false),
    position: Field::Number,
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
    name
    slug
    user
    position
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    user
    name
    slug
    description
    position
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
    name
    slug
    description
    position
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
