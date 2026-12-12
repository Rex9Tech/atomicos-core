# frozen_string_literal: true

# app/serializers/contact_admin_serializer.rb
class ContactAdminSerializer < ApplicationSerializer
  set_type :contact

  attributes :id, :email, :display_name, :user_id, :linked_user_id,
             :last_met_at, :discarded_at, :created_at, :updated_at

  attribute :resolved_display_name, &:resolved_display_name

  attribute :linked, &:linked?

  attribute :has_voice_profile, &:has_voice_profile?

  attribute :user_email do |record|
    record.user&.email
  end

  attribute :user_name do |record|
    record.user&.name.presence || record.user&.username
  end

  attribute :linked_user_email do |record|
    record.linked_user&.email
  end

  attribute :linked_user_name do |record|
    record.linked_user&.name.presence || record.linked_user&.username
  end

  attribute :atoms_count do |record, params|
    counts = params && params[:atom_counts]
    counts ? counts.fetch(record.id, 0) : record.atom_contacts.kept.count
  end

  attribute :metadata, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.metadata.to_h
  end
end
