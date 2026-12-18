# frozen_string_literal: true

# app/jobs/recordings/summarize_fallback_job.rb
#
# Safety net scheduled when V1::RecordingsController#create_finish defers
# summarization for audio upload + diarization. If the audio upload never
# arrives (e.g. app killed, network drop, or rejected size), this clears the
# stale diarization flag and triggers Recordings::SummarizeAtomJob from the
# saved live transcript so the atom never remains stuck in processing.
class Recordings::SummarizeFallbackJob < ApplicationJob
  LOG_PREFIX = "[RECORDING-SUMMARY-FALLBACK]".freeze

  queue_as :ai

  discard_on ActiveRecord::RecordNotFound

  def perform(atom_id, locale = nil)
    atom = Atom.kept.find(atom_id)
    return if atom.status != AtomConstants::Status::PROCESSING || atom.summary_blocks.present?

    has_audio_asset = atom.assets
                          .where(format: AssetConstants::AssetFormat::AUDIO)
                          .where.not(type: AssetConstants::AssetType::ATTACHMENT)
                          .exists?
    return if has_audio_asset && !atom.metadata.diarized

    clear_diarization_queue!(atom)

    if transcript_present?(atom)
      effective_locale = locale.presence || atom.metadata&.locale.presence
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, effective_locale)
      Rails.logger.info("#{LOG_PREFIX} Enqueued fallback summary for atom #{atom.id}")
    else
      atom.update!(status: AtomConstants::Status::COMPLETED)
      Rails.logger.info("#{LOG_PREFIX} Marked empty atom #{atom.id} completed")
    end
  end

  private

  def clear_diarization_queue!(atom)
    return unless atom.metadata.diarization_queued

    atom.metadata.diarization_queued = false
    atom.update!(metadata: atom.metadata)
  end

  def transcript_present?(atom)
    Recording::TranscriptService.full_text_for(atom).present? ||
      Array(atom.transcript_segments).any? { |segment| segment.is_a?(Hash) && segment["text"].present? }
  end
end
