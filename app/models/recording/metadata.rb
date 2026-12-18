# frozen_string_literal: true

# app/models/recording/metadata.rb
# Deterministic metadata contract for Recording sessions (Law U15).
class Recording
  class Metadata < ApplicationMetadata
    attribute :client_platform, :string
    attribute :stt_language, :string
    attribute :contacts, default: -> { [] }
    attribute :upload_failure_reason, :string
    attribute :upload_failure_status, :integer
    attribute :upload_failed_at, :string
    attribute :upload_file_size_bytes, :integer
    attribute :audio_segments, default: -> { [] }
    attribute :segments_finalized, :boolean, default: false
  end
end
