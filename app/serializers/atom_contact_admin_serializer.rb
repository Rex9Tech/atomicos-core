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

  attribute :has_voice_profile do |record|
    record.contact&.has_voice_profile? || false
  end

  attribute :contact_linked do |record|
    record.contact&.linked? || false
  end

  attribute :voice_sample, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.contact&.resolved_voice_sample
  end

  attribute :voice_sample_source, if: proc { |_record, params| params && params[:include_detail] } do |record|
    contact = record.contact
    if contact&.active_linked_user&.voice_sample.present?
      "linked_user"
    elsif contact&.voice_sample.present?
      "contact"
    end
  end

  attribute :contact_linked_user_email, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.contact&.linked_user&.email
  end

  attribute :atom_source, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.atom&.source
  end

  attribute :atom_status, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.atom&.status
  end

  attribute :meeting_started_at, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.atom&.meeting_started_at
  end
end
