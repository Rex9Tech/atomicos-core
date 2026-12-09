# frozen_string_literal: true

# app/serializers/category_admin_serializer.rb
class CategoryAdminSerializer < ApplicationSerializer
  set_type :category

  attributes :id, :name, :slug, :description, :position, :user_id,
             :discarded_at, :created_at, :updated_at

  attribute :user_email do |record|
    record.user&.email
  end

  attribute :user_name do |record|
    record.user&.name.presence || record.user&.username
  end

  attribute :atoms_count do |record, params|
    counts = params && params[:atom_counts]
    counts ? counts.fetch(record.id, 0) : record.atoms.count
  end
end
