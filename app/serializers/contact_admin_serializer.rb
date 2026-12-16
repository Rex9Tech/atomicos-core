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

  attribute :voice_sample, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.resolved_voice_sample
  end

  attribute :voice_sample_source, if: proc { |_record, params| params && params[:include_detail] } do |record|
    if record.active_linked_user&.voice_sample.present?
      "linked_user"
    elsif record.voice_sample.present?
      "contact"
    end
  end

  attribute :atom_contacts, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.atom_contacts.kept.includes(:atom).order(created_at: :desc).limit(50).map do |entry|
      {
        id: entry.id,
        atom_id: entry.atom_id,
        atom_title: entry.atom&.title,
        atom_source: entry.atom&.source,
        meeting_started_at: entry.atom&.meeting_started_at,
        source: entry.source,
        rsvp_status: entry.rsvp_status,
        speaker_label: entry.speaker_label,
        created_at: entry.created_at
      }
    end
  end
end
