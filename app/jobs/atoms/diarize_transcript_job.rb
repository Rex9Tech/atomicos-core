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

  queue_as :ai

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

    bytes = download(asset.url)
    raise "download failed for #{asset.url}" if bytes.blank?

    segments = SpeechService::Diarizer.diarize_full_audio(
      bytes: bytes,
      language: atom.metadata.stt_language,
      known_speakers: known_speakers_for(atom)
    )
    raise "diarization produced no segments" if segments.blank?

    speaker_count = segments.map { |segment| segment[:speaker] }.uniq.length
    formatted_segments = segments.map do |segment|
      {
        "speaker" => segment[:speaker],
        "text" => segment[:text],
        "start" => segment[:start_s],
        "end" => segment[:end_s]
      }
    end

    atom.reload.with_lock do
      return if atom.metadata.diarized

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

    sync_speaker_labels!(atom, formatted_segments)

    Rails.logger.info(
      "#{LOG_PREFIX} atom #{atom.id}: #{segments.length} segments, #{speaker_count} speakers"
    )
    if atom.summary_blocks.blank?
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, locale)
    else
      broadcast(atom)
    end
  rescue ActiveRecord::RecordNotFound
    # Atom deleted while queued - nothing to do.
  end

  private

  def known_speakers_for(atom)
    contact_names = atom.atom_contacts.includes(contact: :linked_user).filter_map do |atom_contact|
      contact = atom_contact.contact
      next if contact.nil? || contact.discarded?

      contact.resolved_display_name.to_s.strip.presence
    end
    owner_name = atom.user&.name.to_s.strip.presence
    ([ owner_name ] + contact_names).compact.uniq(&:downcase)
  end

  def sync_speaker_labels!(atom, formatted_segments)
    unique_labels = Array(formatted_segments).filter_map do |seg|
      seg["speaker"].to_s.strip.presence
    end.uniq(&:downcase)
    return if unique_labels.empty?

    atom.atom_contacts.includes(contact: :linked_user).each do |atom_contact|
      contact = atom_contact.contact
      next if contact.nil? || contact.discarded?

      candidates = [ contact.resolved_display_name, contact.display_name ].filter_map do |name|
        clean = name.to_s.strip.downcase
        clean.presence
      end
      matched = unique_labels.find { |label| candidates.include?(label.downcase) }
      next if matched.blank? || atom_contact.speaker_label == matched

      atom_contact.update(speaker_label: matched)
    end
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} speaker_label sync skipped for #{atom.id}: #{e.message}")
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

  def download(url)
    uri = URI.parse(url.to_s)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 20
    http.read_timeout = 180

    response = http.request(Net::HTTP::Get.new(uri.request_uri))
    response.code.to_i == 200 ? response.body.to_s.b : nil
  rescue => e
    Rails.logger.error("#{LOG_PREFIX} download error: #{e.message}")
    nil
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
