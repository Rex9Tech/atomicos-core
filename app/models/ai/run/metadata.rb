# frozen_string_literal: true

# app/models/ai/run/metadata.rb
# Deterministic metadata contract for Ai::Run executions.
module Ai
  class Run
    class Metadata < ApplicationMetadata
      # Provider API endpoint invoked for this AI inference run (e.g. "chat/completions", "speech_live").
      attribute :endpoint, :string

      # Chat room UUID associated with this inference execution if conversational.
      attribute :room_id, :string

      # Target natural language code requested for generation or translation (e.g. "en", "my").
      attribute :language, :string

      # Specific pipeline analysis task (e.g. "sentiment", "summary", "extraction").
      attribute :analysis_type, :string

      # Number of prompt tokens served from provider prompt cache at discounted rate.
      attribute :cached_tokens, :integer

      # Atom UUID associated with summarization / recording runs.
      attribute :atom_id, :string

      # Triggering flow label (e.g. "url_import", "asset_upload", "recording_finish").
      attribute :flow, :string

      # Audio duration in seconds for live transcription runs.
      attribute :audio_seconds, :float

      # Map-reduce summarization chunk tracking.
      attribute :chunk_index, :integer
      attribute :total_chunks, :integer

      # Diagnostic upstream error status and message for failed runs.
      attribute :http_status, :integer
      attribute :provider_error, :string
    end
  end
end
