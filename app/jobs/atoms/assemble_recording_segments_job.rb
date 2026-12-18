# frozen_string_literal: true

require "open3"
require "tmpdir"

module Atoms
  # Merges incremental recording audio segments into a single atom-owned audio
  # asset via FFmpeg concat on the quarantined :media worker, then hands off
  # to Atoms::DiarizeTranscriptJob and cleans up temporary segment objects.
  class AssembleRecordingSegmentsJob < ApplicationJob
    LOG_PREFIX = "[ATOM-SEGMENTS]".freeze

    queue_as :media

    retry_on StandardError, wait: 15.seconds, attempts: 3 do |job, error|
      recording = ::Recording.find_by(id: job.arguments.first)
      locale = job.arguments[1]
      atom = recording&.atom
      Rails.error.report(
        error,
        handled: true,
        context: {
          job: job.class.name,
          stage: "segment_assembly",
          recording_id: job.arguments.first,
          atom_id: atom&.id
        }.compact
      )
      if atom.present?
        atom.metadata.diarization_queued = false
        atom.update(metadata: atom.metadata)

        NotificationService::Center.recording_failure_alert(
          user: recording.user,
          stage: "segment_assembly",
          reason: error.message,
          atom: atom,
          recording: recording
        )

        if atom.summary_blocks.blank? && ::Recording::TranscriptService.full_text_for(atom).present?
          Recordings::SummarizeAtomJob.perform_later(atom.id, nil, locale)
        elsif atom.summary_blocks.blank?
          atom.metadata.failure_reason ||= "segment_assembly_failed"
          atom.update(
            status: AtomConstants::Status::FAILED,
            recording_status: AtomConstants::RecordingStatus::COMPLETED,
            metadata: atom.metadata
          )
        end
      end
    end

    def perform(recording_id, locale = nil)
      recording = ::Recording.find_by(id: recording_id)
      return if recording.nil? || recording.atom.nil? || recording.metadata.segments_finalized

      atom = recording.atom
      ordered_entries = Array(recording.metadata.audio_segments).sort_by { |entry| entry["sequence_index"].to_i }
      return if ordered_entries.empty?

      asset_ids = ordered_entries.filter_map { |entry| entry["asset_id"].presence }
      assets_by_id = Asset.kept.where(id: asset_ids).index_by(&:id)
      ordered_assets = asset_ids.filter_map { |id| assets_by_id[id] }
      return if ordered_assets.empty?

      total_duration = recording.duration_secs.presence ||
        ordered_entries.sum { |entry| entry["duration_secs"].to_i }.nonzero?

      if ordered_assets.one?
        finalize_single_segment!(recording: recording, atom: atom, asset: ordered_assets.first, duration: total_duration)
      else
        merge_and_finalize_segments!(
          recording: recording,
          atom: atom,
          assets: ordered_assets,
          duration: total_duration
        )
      end

      enqueue_audio_intelligence!(atom, locale)
    end

    private

    def enqueue_audio_intelligence!(atom, locale)
      atom.reload
      transcript_ready = atom.transcript_segments.to_a.any? || atom.summary_blocks.to_a.any?

      unless transcript_ready
        return if atom.metadata.server_stt_queued

        unless CreditsService.sufficient_credits?(atom.user)
          Rails.logger.info("[CREDITS] skipping server STT for atom #{atom.id}: insufficient credits")
          atom.metadata.failure_reason = AtomConstants::FailureReason::INSUFFICIENT_CREDITS
          atom.update!(
            status: AtomConstants::Status::FAILED,
            recording_status: AtomConstants::RecordingStatus::COMPLETED,
            metadata: atom.metadata
          )
          Atoms::ProcessAssetContentJob.notify_insufficient_credits(atom)
          return
        end

        atom.metadata.server_stt_queued = true
        atom.update!(
          status: AtomConstants::Status::PROCESSING,
          recording_status: AtomConstants::RecordingStatus::PROCESSING,
          metadata: atom.metadata
        )
        Atoms::ProcessAssetContentJob.perform_later(atom.id, locale)
        return
      end

      return if atom.metadata.diarized

      atom.metadata.diarization_queued = true
      atom.update!(metadata: atom.metadata)
      Atoms::DiarizeTranscriptJob.perform_later(atom.id, locale)
    end

    def finalize_single_segment!(recording:, atom:, asset:, duration:)
      finalized = false
      recording.with_lock do
        recording.reload
        break if recording.metadata.segments_finalized

        asset.update!(
          assetable: atom,
          type: AssetConstants::AssetType::GENERAL,
          title: recording.title,
          duration_secs: duration || asset.duration_secs
        )
        recording.metadata.segments_finalized = true
        recording.save!
        finalized = true
      end
      Rails.logger.info("#{LOG_PREFIX} Attached single segment #{asset.id} to atom #{atom.id}") if finalized
    end

    def merge_and_finalize_segments!(recording:, atom:, assets:, duration:)
      Dir.mktmpdir("atomicos-segments-") do |dir|
        list_lines = assets.each_with_index.map do |asset, idx|
          ext = asset.extension.presence || "m4a"
          local_path = File.join(dir, format("seg_%04d.%s", idx, ext))
          download_segment_to_file(asset, local_path)
          "file '#{local_path.gsub("'", "'\\''")}'"
        end

        list_path = File.join(dir, "concat.txt")
        File.write(list_path, "#{list_lines.join("\n")}\n")
        merged_path = File.join(dir, "merged.m4a")

        concat_segments!(list_path: list_path, merged_path: merged_path)

        filename = "recording_#{recording.id}.m4a"
        storage_key = AssetConstants::AssetName.for_user(
          user_id: recording.user_id,
          type: AssetConstants::AssetType::GENERAL,
          original_filename: filename
        )
        uploaded = StorageService::Client.upload(
          merged_path,
          storage_key: storage_key,
          resource_type: "video",
          metadata: { original_filename: filename }
        )

        merged_created = false
        recording.with_lock do
          recording.reload
          break if recording.metadata.segments_finalized

          Asset.create!(
            name: uploaded[:storage_key],
            title: recording.title,
            url: uploaded[:url],
            type: AssetConstants::AssetType::GENERAL,
            format: AssetConstants::AssetFormat::AUDIO,
            extension: "m4a",
            size_bytes: uploaded[:bytes] || File.size(merged_path),
            duration_secs: duration,
            source: AssetConstants::AssetSource::UPLOAD,
            assetable: atom,
            storage_key: uploaded[:storage_key],
            status: MediaConstants::Status::READY,
            created_by_id: recording.user_id,
            metadata: { original_filename: filename }
          )
          recording.metadata.segments_finalized = true
          recording.save!
          merged_created = true
        end

        if merged_created
          Asset.purge_and_destroy_all!(Asset.where(id: assets.map(&:id)))
          Rails.logger.info("#{LOG_PREFIX} Merged #{assets.size} segments onto atom #{atom.id}")
        end
      end
    end

    def download_segment_to_file(asset, destination_path)
      result = StorageService::Client.download(asset.storage_key, destination_path)
      return destination_path if File.exist?(destination_path) && File.size(destination_path).positive?

      File.binwrite(destination_path, result.to_s)
      raise "Empty downloaded segment #{asset.id}" unless File.size(destination_path).positive?

      destination_path
    end

    def concat_segments!(list_path:, merged_path:)
      _out, copy_err, copy_status = Open3.capture3(
        "ffmpeg", "-y", "-f", "concat", "-safe", "0", "-i", list_path, "-c", "copy", merged_path
      )
      return if copy_status.success? && File.exist?(merged_path) && File.size(merged_path).positive?

      Rails.logger.warn("#{LOG_PREFIX} Stream copy concat fell back to transcode: #{copy_err.to_s.lines.last&.strip}")
      _out, aac_err, aac_status = Open3.capture3(
        "ffmpeg", "-y", "-f", "concat", "-safe", "0", "-i", list_path,
        "-c:a", "aac", "-b:a", "64k", "-ac", "1", "-ar", "24000", merged_path
      )
      return if aac_status.success? && File.exist?(merged_path) && File.size(merged_path).positive?

      raise "FFmpeg segment concat failed: #{aac_err}"
    end
  end
end
