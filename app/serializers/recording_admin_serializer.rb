# frozen_string_literal: true

# app/serializers/recording_admin_serializer.rb
class RecordingAdminSerializer < ApplicationSerializer
  set_type :recording

  attributes :id, :title, :status, :duration_secs, :started_at, :ended_at,
             :atom_id, :user_id, :metadata, :discarded_at, :created_at, :updated_at

  attribute :user_email do |record|
    record.user&.email
  end

  attribute :user_name do |record|
    record.user&.name.presence || record.user&.username
  end

  attribute :atom_title do |record|
    record.atom&.title
  end

  attribute :transcript_chunks_count do |record, params|
    counts = params && params[:transcript_counts]
    counts ? counts.fetch(record.id, 0) : record.transcripts.count
  end

  attribute :transcript_chars_count do |record, params|
    chars = params && params[:transcript_chars]
    chars ? chars.fetch(record.id, 0) : record.transcripts.sum(:char_count)
  end

  attribute :transcripts, if: proc { |_record, params| params && params[:include_detail] } do |record|
    record.transcripts.ordered.map do |chunk|
      {
        id: chunk.id,
        sequence_index: chunk.sequence_index,
        started_at_secs: chunk.started_at_secs,
        ended_at_secs: chunk.ended_at_secs,
        char_count: chunk.char_count,
        text: chunk.text,
        created_at: chunk.created_at
      }
    end
  end
end
