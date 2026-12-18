# frozen_string_literal: true

# app/models/atom/metadata.rb
# Deterministic metadata contract for Atom captures, URLs, transcripts, and reminders.
class Atom
  class Metadata < ApplicationMetadata
    # Source webpage URL for URL-imported atoms.
    attribute :url, :string

    # Extracted raw webpage text used when summarizing URL-imported atoms.
    attribute :content, :string

    # Preferred spoken language code for STT / diarization (e.g. "en", "my").
    attribute :stt_language, :string

    # Active UI locale captured at creation ("en" or "my") for background AI and notifications.
    attribute :locale, :string

    # Client IANA timezone or UTC offset captured when creating/processing the atom.
    attribute :timezone, :string

    # Resolved follow-up meetings and tasks with UTC schedules and local windows.
    attribute :reminders

    # AI-suggested speaker labels cached for the atom's speaker-renaming sheet.
    attribute :suggested_speakers

    # Compact AI-generated keynote phrases stored separately from user-authored atom.note.
    attribute :smart_notes

    # Document ingestion and resumable map-reduce state.
    attribute :document_truncated, :boolean
    attribute :document_ocr_used, :boolean
    attribute :document_notice, :string
    attribute :summary_chunks

    # Background processing flags.
    attribute :server_stt_queued, :boolean
    attribute :diarization_queued, :boolean
    attribute :diarized, :boolean
    attribute :summarized_without_audio, :boolean
    attribute :failure_reason, :string

    validate :validate_reminders_shape
    validate :validate_suggested_speakers_shape
    validate :validate_smart_notes_shape
    validate :validate_summary_chunks_shape

    # Deterministically resolves a reminder's identifier, backfilling legacy
    # reminder hashes created without an explicit `"id"` key.
    def self.reminder_id_for(item, index)
      item[AtomConstants::ReminderKey::ID].presence&.to_s || "rem_#{index + 1}"
    end

    # Resolves reminder confirmation state, treating legacy records without an
    # explicit `"status"` key as confirmed.
    def self.reminder_status_for(item)
      raw = item[AtomConstants::ReminderKey::STATUS].to_s.strip.downcase
      AtomConstants::ReminderStatus::ALL.include?(raw) ? raw : AtomConstants::ReminderStatus::CONFIRMED
    end

    private

    def validate_reminders_shape
      return if reminders.nil?
      return errors.add(:reminders, "must be an array") unless reminders.is_a?(Array)
      return if reminders.all? { |entry| entry.is_a?(Hash) }

      errors.add(:reminders, "entries must be objects")
    end

    def validate_suggested_speakers_shape
      return if suggested_speakers.nil?
      return errors.add(:suggested_speakers, "must be an array") unless suggested_speakers.is_a?(Array)
      return if suggested_speakers.all? { |entry| entry.is_a?(String) }

      errors.add(:suggested_speakers, "entries must be strings")
    end

    def validate_smart_notes_shape
      return if smart_notes.nil?
      return errors.add(:smart_notes, "must be an array") unless smart_notes.is_a?(Array)
      return if smart_notes.all? { |entry| entry.is_a?(String) }

      errors.add(:smart_notes, "entries must be strings")
    end

    def validate_summary_chunks_shape
      return if summary_chunks.nil?
      return if summary_chunks.is_a?(Hash)

      errors.add(:summary_chunks, "must be an object")
    end
  end
end
