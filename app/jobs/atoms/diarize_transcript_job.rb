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
    locale = job.arguments[1]
    if atom
      atom.metadata.diarization_queued = false
      atom.update(metadata: atom.metadata)
      if atom.summary_blocks.blank?
        Recordings::SummarizeAtomJob.perform_later(atom.id, nil, locale)
      else
        job.send(:broadcast, atom)
      end
      NotificationService::Center.recording_failure_alert(
        user: atom.user,
        stage: "diarization",
        reason: error.message,
        atom: atom,
        recording: atom.recording,
        notify_user: false
      )
    end
    Rails.logger.error(
      "#{LOG_PREFIX} gave up on atom #{job.arguments.first}: #{error.message}"
    )
  end

  def perform(atom_id, locale = nil)
    atom = Atom.find(atom_id)
    unless atom.source == AtomConstants::Source::MEETING
      clear_diarization_queue(atom, locale)
      return
    end
    if atom.metadata.diarized
      clear_diarization_queue(atom, locale)
      return
    end

    asset = atom.assets
                .where(format: AssetConstants::AssetFormat::AUDIO)
                .where.not(type: AssetConstants::AssetType::ATTACHMENT)
                .order(created_at: :desc)
                .first
    if asset.blank?
      clear_diarization_queue(atom, locale)
      return
    end

    segments = nil
    Dir.mktmpdir("atom-diarize-") do |dir|
      ext = asset.extension.presence || "wav"
      local_path = File.join(dir, "source.#{ext}")
      downloaded = download_to_file(asset, local_path)
      raise "download failed for #{asset.storage_key.presence || asset.url}" unless downloaded

      segments = SpeechService::Diarizer.diarize_audio_file(
        path: local_path,
        language: atom.metadata.stt_language,
        known_speakers: known_speakers_for(atom),
        reference_samples: reference_samples_for(atom)
      )
      raise "diarization produced no segments" if segments.blank?

      segments = apply_solo_owner_identity(atom, segments)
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
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, locale)
    else
      broadcast(atom)
    end
  rescue ActiveRecord::RecordNotFound
    # Atom deleted while queued - nothing to do.
  end

  private

  def owner_display_name(user)
    return nil if user.nil?

    user.name.to_s.strip.presence || user.username.to_s.strip.presence
  end

  def workspace_voice_contacts_for(atom, limit:)
    return [] if atom.user.nil?

    atom.user.contacts.kept
        .left_joins(:linked_user)
        .where(
          "contacts.voice_sample IS NOT NULL OR " \
          "(users.voice_sample IS NOT NULL AND users.discarded_at IS NULL AND users.confirmed_at IS NOT NULL)"
        )
        .includes(:linked_user)
        .recent
        .limit(limit)
        .to_a
  end

  def known_speakers_for(atom)
    attached_contacts = atom.atom_contacts.includes(contact: :linked_user).filter_map do |atom_contact|
      contact = atom_contact.contact
      next if contact.nil? || contact.discarded?

      contact.resolved_display_name.to_s.strip.presence
    end
    workspace_voice_contacts = workspace_voice_contacts_for(atom, limit: SpeechService::Diarizer::MAX_SPEAKERS)
                               .filter_map { |c| c.resolved_display_name.to_s.strip.presence }

    ([ owner_display_name(atom.user) ] + attached_contacts + workspace_voice_contacts).compact.uniq(&:downcase)
  end

  def reference_samples_for(atom)
    max_samples = SpeechService::Diarizer::MAX_SPEAKERS - 1
    samples = []
    seen_labels = Set.new

    if atom.user&.voice_sample.present?
      owner_label = owner_display_name(atom.user)
      pcm = owner_label.present? ? SpeechService::VoiceSampleService.decode_to_pcm(atom.user.voice_sample) : nil
      if pcm.present?
        seen_labels << owner_label.downcase
        samples << { label: owner_label, pcm: pcm }
      end
    end

    attached = atom.atom_contacts.includes(contact: :linked_user).filter_map(&:contact)
    recent_voice = workspace_voice_contacts_for(atom, limit: max_samples)

    (attached + recent_voice).uniq(&:id).each do |contact|
      break if samples.length >= max_samples
      next if contact.nil? || contact.discarded?

      voice_clip = contact.resolved_voice_sample
      next if voice_clip.blank?

      label = contact.resolved_display_name.to_s.strip
      next if label.blank? || seen_labels.include?(label.downcase)

      pcm = SpeechService::VoiceSampleService.decode_to_pcm(voice_clip)
      next if pcm.blank?

      seen_labels << label.downcase
      samples << { label: label, pcm: pcm }
    end

    samples
  end

  def apply_solo_owner_identity(atom, segments)
    return segments unless atom.atom_contacts.kept.empty?

    unique_labels = segments.map { |seg| seg[:speaker].to_s.strip }.reject(&:blank?).uniq(&:downcase)
    return segments unless unique_labels.length == 1

    single_label = unique_labels.first
    return segments unless SpeechService::SpeakerNamer.placeholder?(single_label)

    owner_name = owner_display_name(atom.user)
    return segments if owner_name.blank?

    segments.map { |seg| seg.merge(speaker: owner_name) }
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

    owner_name = owner_display_name(atom.user)&.downcase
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
    owner_name = owner_display_name(owner)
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
    if atom.metadata.diarization_queued
      atom.metadata.diarization_queued = false
      atom.update!(metadata: atom.metadata)
    end
    if atom.summary_blocks.blank?
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, locale)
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
