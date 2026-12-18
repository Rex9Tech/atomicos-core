# frozen_string_literal: true

# app/jobs/recordings/sweep_stuck_atoms_job.rb
#
# Recurring sweeper (every 5 minutes) that recovers meeting atoms stranded in
# `processing` after recording completion (e.g. lost Sidekiq/SolidQueue enqueues
# or failed background audio uploads).
class Recordings::SweepStuckAtomsJob < ApplicationJob
  LOG_PREFIX = "[STUCK-ATOM-SWEEPER]".freeze
  STUCK_AFTER = 5.minutes
  AUDIO_DIARIZATION_GRACE = 15.minutes

  queue_as :ai

  def perform
    Atom.kept
        .where(
          status: AtomConstants::Status::PROCESSING,
          recording_status: [
            AtomConstants::RecordingStatus::COMPLETED,
            AtomConstants::RecordingStatus::PROCESSING
          ]
        )
        .where("updated_at < ?", STUCK_AFTER.ago)
        .find_each do |atom|
      recover!(atom)
    rescue StandardError => e
      Rails.logger.warn("#{LOG_PREFIX} Failed recovery for atom #{atom.id}: #{e.message}")
    end
  end

  private

  def recover!(atom)
    locale = atom.metadata.locale.presence
    if atom.summary_blocks.present?
      atom.metadata.diarization_queued = false
      atom.update!(status: AtomConstants::Status::COMPLETED, metadata: atom.metadata)
      Recordings::SummarizeAtomJob.notify_completed(atom, locale: locale)
      Rails.logger.info("#{LOG_PREFIX} Finalized atom #{atom.id} with existing summary")
      return
    end

    audio_asset = atom.assets
                      .where(format: AssetConstants::AssetFormat::AUDIO)
                      .where.not(type: AssetConstants::AssetType::ATTACHMENT)
                      .order(created_at: :desc)
                      .first

    if audio_asset.present? && !atom.metadata.diarized && audio_asset.created_at > AUDIO_DIARIZATION_GRACE.ago
      atom.touch
      diarize_args = [ atom.id ]
      diarize_args << locale if locale
      Atoms::DiarizeTranscriptJob.perform_later(*diarize_args)
      Rails.logger.info("#{LOG_PREFIX} Re-enqueued diarization for atom #{atom.id}")
      return
    end

    atom.metadata.diarization_queued = false

    if transcript_present?(atom)
      atom.update!(metadata: atom.metadata, updated_at: Time.current)
      summarize_args = [ atom.id, nil ]
      summarize_args << locale if locale
      Recordings::SummarizeAtomJob.perform_later(*summarize_args)
      Rails.logger.info("#{LOG_PREFIX} Enqueued summarize recovery for atom #{atom.id}")
    elsif audio_asset.present?
      atom.update!(metadata: atom.metadata, updated_at: Time.current)
      asset_args = [ atom.id ]
      asset_args << locale if locale
      Atoms::ProcessAssetContentJob.perform_later(*asset_args)
      Rails.logger.info("#{LOG_PREFIX} Enqueued audio asset recovery for atom #{atom.id}")
    else
      atom.update!(status: AtomConstants::Status::COMPLETED, metadata: atom.metadata)
      if atom.duration_secs.to_i.positive?
        Rails.error.report(
          StandardError.new("No transcript or audio arrived within grace window (#{atom.duration_secs}s meeting)"),
          handled: true,
          context: {
            job: self.class.name,
            stage: "empty_recording",
            atom_id: atom.id,
            recording_id: atom.recording&.id
          }.compact
        )
        NotificationService::Center.recording_failure_alert(
          user: atom.user,
          stage: "empty_recording",
          reason: "No transcript or audio arrived within grace window (#{atom.duration_secs}s meeting)",
          atom: atom,
          recording: atom.recording
        )
      end
      SocketService::Client.broadcast(
        user_id: atom.user_id,
        message: "",
        data: {
          type: NotificationConstants::NotificationType::ATOM_UPDATED,
          atom_id: atom.id,
          silent: true
        }
      )
      Rails.logger.info("#{LOG_PREFIX} Completed empty stuck atom #{atom.id}")
    end
  end

  def transcript_present?(atom)
    Recording::TranscriptService.full_text_for(atom).present? ||
      Array(atom.transcript_segments).any? { |segment| segment.is_a?(Hash) && segment["text"].present? }
  end
end
