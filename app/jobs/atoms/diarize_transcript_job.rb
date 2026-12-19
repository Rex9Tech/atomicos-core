# app/jobs/atoms/diarize_transcript_job.rb
#
# Post-finish speaker diarization: reruns the whole uploaded recording through
# SpeechService::Diarizer so the atom's transcript is labelled end to end -
# the live pipeline can miss the tail of a recording (it diarizes slightly
# behind the audio), and short recordings fall back to unlabelled text when
# the client's coverage check fails.
#
# Runs OFF the upload request like ProcessAssetContentJob: diarization makes
# provider calls that recover on their own (503/429 windows).
class Atoms::DiarizeTranscriptJob < ApplicationJob
  LOG_PREFIX = "[ATOM-DIARIZE]".freeze

  queue_as :media

  retry_on StandardError, wait: 30.seconds, attempts: 4 do |job, error|
    atom = Atom.find_by(id: job.arguments.first)
    locale = job.arguments[1].presence || atom&.metadata&.locale.presence
    if atom
      atom.metadata.diarization_queued = false
      atom.update(metadata: atom.metadata)
      if atom.summary_blocks.blank?
        Recordings::SummarizeAtomJob.perform_later(atom.id, nil, locale)
      else
        job.send(:broadcast, atom)
      end
    end
    Rails.error.report(
      error,
      handled: true,
      context: {
        job: job.class.name,
        stage: "diarization",
        atom_id: job.arguments.first,
        recording_id: atom&.recording&.id
      }.compact
    )
    Rails.logger.error(
      "#{LOG_PREFIX} gave up on atom #{job.arguments.first}: #{error.message}"
    )
  end

  def perform(atom_id, locale = nil)
    atom = Atom.find(atom_id)
    effective_locale = locale.presence || atom.metadata&.locale.presence
    unless atom.source == AtomConstants::Source::MEETING
      clear_diarization_queue(atom, effective_locale)
      return
    end
    if atom.metadata.diarized
      clear_diarization_queue(atom, effective_locale)
      return
    end

    asset = atom.assets
                .where(format: AssetConstants::AssetFormat::AUDIO)
                .where.not(type: AssetConstants::AssetType::ATTACHMENT)
                .order(created_at: :desc)
                .first
    if asset.blank?
      clear_diarization_queue(atom, effective_locale)
      return
    end

    segments = nil
    diarize_result = nil
    Dir.mktmpdir("atom-diarize-") do |dir|
      ext = asset.extension.presence || "wav"
      local_path = File.join(dir, "source.#{ext}")
      downloaded = download_to_file(asset, local_path)
      raise "download failed for #{asset.storage_key.presence || asset.url}" unless downloaded

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      diarize_result = SpeechService::Diarizer.diarize_audio_file(
        path: local_path,
        language: atom.metadata.stt_language,
        known_speakers: Atoms::SpeakerVoiceContext.known_speakers_for(atom),
        reference_samples: Atoms::SpeakerVoiceContext.reference_samples_for(atom)
      )
      latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      segments = diarize_result.is_a?(Hash) ? diarize_result[:segments] : diarize_result
      if segments.present? && !Atoms::SpeakerVoiceContext.truncated_or_blank_segments?(atom, segments)
        record_diarization_run(atom, diarize_result, segments, latency_ms)
      elsif Atoms::SpeakerVoiceContext.truncated_or_blank_segments?(atom, segments)
        fallback_segments = fallback_full_transcription(atom, local_path)
        segments = fallback_segments if fallback_segments.present?
      end
      raise "diarization produced no segments" if segments.blank?

      segments = Atoms::SpeakerVoiceContext.apply_solo_owner_identity(atom, segments)
      speaker_count = segments.map { |segment| segment[:speaker] }.uniq.length
      formatted_segments = segments.map do |segment|
        {
          "speaker" => segment[:speaker],
          "text" => segment[:text],
          "start" => segment[:start_s],
          "end" => segment[:end_s]
        }
      end

      already_diarized = false
      atom.reload.with_lock do
        if atom.metadata.diarized
          already_diarized = true
          next
        end

        atom.metadata.diarized = true
        atom.metadata.diarization_queued = false
        verified_count = atom.atom_contacts.kept.count
        best_count = [
          atom.participants_count.to_i,
          (verified_count.positive? ? verified_count + 1 : 0),
          speaker_count
        ].max
        updates = {
          transcript_segments: formatted_segments,
          metadata: atom.metadata
        }
        updates[:participants_count] = best_count if best_count > 1
        atom.update!(updates)
      end

      unless already_diarized
        sync_speaker_labels!(atom, formatted_segments)
        auto_enroll_voices!(atom, local_path, formatted_segments)

        Rails.logger.info(
          "#{LOG_PREFIX} atom #{atom.id}: #{segments.length} segments, #{speaker_count} speakers"
        )
      end
    end

    if atom.summary_blocks.blank?
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, effective_locale)
    elsif atom.metadata.summarized_without_audio
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, effective_locale, force: true)
    else
      broadcast(atom)
    end
  rescue ActiveRecord::RecordNotFound
    # Atom deleted while queued - nothing to do.
  end

  private

  def record_diarization_run(atom, diarize_result, segments, latency_ms)
    return if atom.user.nil?

    route = SpeechService::Client.diarization_route
    model = diarize_result.is_a?(Hash) ? (diarize_result[:model].presence || route[:model]) : route[:model]
    usage = diarize_result.is_a?(Hash) ? diarize_result[:usage] : nil
    audio_seconds = if diarize_result.is_a?(Hash) && diarize_result[:audio_seconds].to_f.positive?
      diarize_result[:audio_seconds].to_f
    else
      atom.duration_secs.to_f
    end
    output_chars = Array(segments).sum { |seg| seg[:text].to_s.length }

    Ai::RunService.record_direct_run!(
      user: atom.user,
      feature: AiConstants::RunFeature::DIARIZE,
      provider: route[:provider],
      model: model,
      output_chars: output_chars,
      usage: usage,
      audio_seconds: audio_seconds.positive? ? audio_seconds : nil,
      latency_ms: latency_ms,
      metadata: {
        AiConstants::RequestMetadata::ATOM_ID => atom.id,
        AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::POST_FINISH_DIARIZE
      }
    )
  end

  def fallback_full_transcription(atom, local_path)
    return nil unless File.exist?(local_path) && File.size(local_path).positive?

    route = SpeechService::Client.batch_transcribe_route
    run = Ai::RunService.start_transcribe(
      user: atom.user,
      provider: route[:provider],
      model: route[:model],
      metadata: {
        AiConstants::RequestMetadata::ATOM_ID => atom.id,
        AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::POST_FINISH_DIARIZE
      }
    )
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = File.open(local_path, "rb") do |audio_file|
      SpeechService::Client.speech_to_text_from_file(
        audio: audio_file,
        language: atom.metadata.stt_language.presence
      )
    end
    latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
    if result[:error].present?
      Ai::RunService.finish_transcribe(run, latency_ms: latency_ms, error: result[:error])
      return nil
    end

    text = result[:text].to_s.strip
    if text.blank?
      Ai::RunService.finish_transcribe(run, latency_ms: latency_ms, error: "empty transcript")
      return nil
    end

    end_s = result[:duration_seconds].to_f.positive? ? result[:duration_seconds].to_f : atom.duration_secs.to_f
    Ai::RunService.finish_transcribe(
      run,
      audio_seconds: end_s.positive? ? end_s : nil,
      transcript_chars: text.length,
      latency_ms: latency_ms,
      usage: result[:usage],
      model: result[:model]
    )
    [ { speaker: SpeechService::SpeakerNamer.for_index(1), text: text, start_s: 0.0, end_s: end_s } ]
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} fallback_full_transcription failed for atom #{atom.id}: #{e.message}")
    nil
  end

  def sync_speaker_labels!(atom, formatted_segments)
    unique_labels = Array(formatted_segments).filter_map do |seg|
      seg["speaker"].to_s.strip.presence
    end.uniq(&:downcase)
    return if unique_labels.empty?

    matched_contact_ids = Set.new
    atom.atom_contacts.includes(contact: :linked_user).each do |atom_contact|
      contact = atom_contact.contact
      next if contact.nil? || contact.discarded?

      candidates = [ contact.resolved_display_name, contact.display_name ].filter_map do |name|
        clean = name.to_s.strip.downcase
        clean.presence
      end
      matched = unique_labels.find { |label| candidates.include?(label.downcase) }
      next if matched.blank?

      matched_contact_ids << contact.id
      next if atom_contact.speaker_label == matched

      atom_contact.update(speaker_label: matched)
    end

    owner_name = Atoms::SpeakerVoiceContext.owner_display_name(atom.user)&.downcase
    unattached_contacts = atom.user&.contacts&.kept&.includes(:linked_user)&.where&.not(id: matched_contact_ids.to_a) || []
    unattached_contacts.each do |contact|
      candidates = [ contact.resolved_display_name, contact.display_name ].filter_map do |name|
        clean = name.to_s.strip.downcase
        clean.presence
      end
      matched = unique_labels.find do |label|
        lower = label.downcase
        next false if owner_name.present? && lower == owner_name

        candidates.include?(lower)
      end
      next if matched.blank?

      Contacts::SyncService.upsert_from_speaker!(
        atom: atom,
        display_name: contact.resolved_display_name,
        email: contact.email,
        speaker_label: matched,
        source: ContactConstants::Source::TRANSCRIPT
      )
    end
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} speaker_label sync skipped for #{atom.id}: #{e.message}")
  end

  def auto_enroll_voices!(atom, audio_path, formatted_segments)
    owner = atom.user
    owner_name = Atoms::SpeakerVoiceContext.owner_display_name(owner)
    if owner&.voice_sample.blank? && owner_name.present?
      if formatted_segments.any? { |seg| seg["speaker"].to_s.strip.casecmp?(owner_name) }
        sample = SpeechService::VoiceSampleService.extract_from_audio_file(
          path: audio_path,
          segments: formatted_segments,
          speaker: owner_name
        )
        owner.update(voice_sample: sample) if sample.present?
      end
    end

    atom.atom_contacts.includes(contact: :linked_user).each do |atom_contact|
      contact = atom_contact.contact
      next if contact.nil? || contact.discarded? || contact.resolved_voice_sample.present?

      target_label = atom_contact.speaker_label.presence || contact.resolved_display_name
      next if target_label.blank?
      next unless formatted_segments.any? { |seg| seg["speaker"].to_s.strip.casecmp?(target_label) }

      sample = SpeechService::VoiceSampleService.extract_from_audio_file(
        path: audio_path,
        segments: formatted_segments,
        speaker: target_label
      )
      contact.update(voice_sample: sample) if sample.present?
    end
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} auto voice enrollment skipped for #{atom.id}: #{e.message}")
  end

  def clear_diarization_queue(atom, locale = nil)
    effective_locale = locale.presence || atom.metadata&.locale.presence
    if atom.metadata.diarization_queued
      atom.metadata.diarization_queued = false
      atom.update!(metadata: atom.metadata)
    end
    if atom.summary_blocks.blank?
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, effective_locale)
    else
      broadcast(atom)
    end
  end

  def download_to_file(asset, destination_path)
    if asset.storage_key.present?
      StorageService::Client.download(asset.storage_key, destination_path)
      return File.exist?(destination_path) && File.size(destination_path).positive?
    end

    return false if asset.url.blank?

    uri = URI.parse(asset.url.to_s)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 20
    http.read_timeout = 300

    success = false
    http.request_get(uri.request_uri) do |response|
      if response.code.to_i == 200
        File.open(destination_path, "wb") do |file|
          response.read_body { |chunk| file.write(chunk) }
        end
        success = File.exist?(destination_path) && File.size(destination_path).positive?
      end
    end
    success
  rescue => e
    Rails.logger.error("#{LOG_PREFIX} download error: #{e.message}")
    false
  end

  def broadcast(atom)
    SocketService::Client.broadcast(
      user_id: atom.user_id,
      message: "",
      data: {
        type: NotificationConstants::NotificationType::ATOM_UPDATED,
        atom_id: atom.id,
        silent: true
      }
    )
  end
end
