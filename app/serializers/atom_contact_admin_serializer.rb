# frozen_string_literal: true

# app/serializers/atom_contact_admin_serializer.rb
class AtomContactAdminSerializer < ApplicationSerializer
  set_type :atom_contact

  attributes :id, :atom_id, :contact_id, :source, :rsvp_status,
             :speaker_label, :discarded_at, :created_at, :updated_at

  attribute :atom_title do |record|
    record.atom&.title
  end

  attribute :contact_email do |record|
    record.contact&.email
  end

  attribute :contact_display_name do |record|
    record.contact&.resolved_display_name
  end

  attribute :user_id do |record|
    record.atom&.user_id
  end

  attribute :user_email do |record|
    record.atom&.user&.email
  end
end
