# frozen_string_literal: true

# app/serializers/atom_admin_serializer.rb
class AtomAdminSerializer < ApplicationSerializer
  set_type :atom

  attributes :id, :title, :source, :status, :recording_status, :duration_secs,
             :participants_count, :share_token, :shared_at,
             :meeting_started_at, :meeting_ended_at,
             :category_id, :user_id, :room_id,
             :discarded_at, :created_at, :updated_at

  attribute :shared, &:shared?

  attribute :user_email do |record|
    record.user&.email
  end

  attribute :user_name do |record|
    record.user&.name.presence || record.user&.username
  end

  attribute :category_name do |record|
    record.category&.name
  end

  attribute :assets_count do |record, params|
    counts = params && params[:asset_counts]
    counts ? counts.fetch(record.id, 0) : record.assets.count
  end

  attribute :transcript_chunks_count do |record, params|
    counts = params && params[:transcript_counts]
    counts ? counts.fetch(record.id, 0) : record.transcripts.count
  end

  attribute :summary_blocks_count do |record|
    record.summary_blocks.is_a?(Array) ? record.summary_blocks.size : 0
  end

  attribute :reminders_count do |record|
    reminders = record.metadata.to_h[AtomConstants::MetadataKey::REMINDERS]
    reminders.is_a?(Array) ? reminders.size : 0
  end

  attribute :recording_id do |record, params|
    ids = params && params[:recording_ids]
    ids ? ids[record.id] : record.recording&.id
  end

  attribute :note, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.note
  end

  attribute :summary_blocks, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.summary_blocks
  end

  attribute :transcript_segments, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.transcript_segments
  end

  attribute :keywords, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.keywords
  end

  attribute :entities, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.entities
  end

  attribute :metadata, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.metadata.to_h
  end

  attribute :assets, if: proc { |_record, params| params && params[:include_detail] } do |record|
    AssetSerializer.collection_attributes(record.assets)
  end

  attribute :atom_contacts, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.atom_contacts.kept.includes(contact: :linked_user).order(created_at: :asc).map do |entry|
      contact = entry.contact
      {
        id: entry.id,
        contact_id: entry.contact_id,
        display_name: contact&.resolved_display_name,
        email: contact&.email,
        source: entry.source,
        rsvp_status: entry.rsvp_status,
        speaker_label: entry.speaker_label,
        linked: contact&.linked? || false,
        has_voice_profile: contact&.has_voice_profile? || false
      }
    end
  end
end
