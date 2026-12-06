# app/serializers/atom_serializer.rb

class AtomSerializer < ApplicationSerializer
  attributes :id, :title, :source, :status, :duration_secs, :participants_count,
             :summary_blocks, :transcript_segments, :note, :room_id,
             :recording_status, :metadata, :keywords, :entities,
             :category_id, :meeting_started_at, :meeting_ended_at,
             :created_at, :updated_at, :recording_id

  # The recording session behind this atom (meeting flow) — the app uses it
  # to retry a summary that never landed.
  def recording_id
    object.recording&.id
  end
end
