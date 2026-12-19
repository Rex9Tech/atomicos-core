# app/jobs/atoms/process_asset_content_job.rb
#
# Processes an atom's uploaded audio (STT + AI summary + diarization), image
# (OCR + AI summary), or document (PDF/DOCX/XLSX/PPTX/RTF/plain-text
# extraction + scanned PDF OCR fallback + AI summary) asynchronously on the
# :media queue, then marks it completed and broadcasts + sends a push
# notification so users never have to wait on the screen.
require "tmpdir"

class Atoms::ProcessAssetContentJob < ApplicationJob
  LOG_PREFIX = "[ATOM-ASSET]".freeze
  PROCESSABLE_FORMATS = [
    AssetConstants::AssetFormat::AUDIO,
    AssetConstants::AssetFormat::DOC,
    AssetConstants::AssetFormat::IMAGE
  ].freeze

  queue_as :media

  # Transcription + summarization are provider calls that usually recover on
  # their own (503/429 windows roll within a minute): retry on a short fixed
  # cadence, then surface the failure on the atom and alert the client.
  retry_on StandardError, wait: 20.seconds, attempts: 5 do |job, error|
    atom = Atom.find_by(id: job.arguments.first)
    if atom
      atom.update(status: AtomConstants::Status::FAILED)
      broadcast_failed(atom)
    end
    Rails.error.report(
      error,
      handled: true,
      context: {
        job: job.class.name,
        stage: "asset_processing",
        atom_id: job.arguments.first,
        recording_id: atom&.recording&.id
      }.compact
    )
    Rails.logger.error(
      "#{LOG_PREFIX} Gave up on atom #{job.arguments.first}: #{error.message}"
    )
  end

  def self.default_title_key_for(atom)
    case atom&.source
    when AtomConstants::Source::MEETING then MessageService::Notification::ATOM_DEFAULT_TITLE_MEETING
    when AtomConstants::Source::ASSET then MessageService::Notification::ATOM_DEFAULT_TITLE_ASSET
    else MessageService::Notification::ATOM_DEFAULT_TITLE_NOTE
    end
  end

  def self.broadcast_failed(atom)
    NotificationService::Center.with_user_locale(atom.user, locale: atom.metadata&.locale) do
      title = atom.title.presence || MessageService::Notification.t(default_title_key_for(atom))
      notify_atom_status(
        atom,
        operation_id: "atom_asset_failed:#{atom.id}",
        title: MessageService::Notification.t(MessageService::Notification::ATOM_PROCESSING_FAILED_TITLE),
        message: MessageService::Notification.t(MessageService::Notification::ATOM_PROCESSING_FAILED_BODY, title: title),
        push_body: MessageService::Notification.t(MessageService::Notification::ATOM_PROCESSING_FAILED_PUSH_BODY, title: title),
        operation_status: NotificationConstants::OperationStatus::FAILED
      )
    end
  end

  def self.notify_insufficient_credits(atom)
    NotificationService::Center.with_user_locale(atom.user, locale: atom.metadata&.locale) do
      title = atom.title.presence || MessageService::Notification.t(default_title_key_for(atom))
      body = MessageService::Notification.t(MessageService::Notification::ATOM_INSUFFICIENT_CREDITS_PROCESSING_BODY, title: title)
      notify_atom_status(
        atom,
        operation_id: "atom_asset:#{atom.id}",
        title: MessageService::Notification.t(MessageService::Notification::ATOM_INSUFFICIENT_CREDITS_TITLE),
        message: body,
        push_body: body,
        operation_status: NotificationConstants::OperationStatus::FAILED
      )
    end
  end

  def self.notify_atom_status(atom, operation_id:, title:, message:, push_body:, operation_status:)
    NotificationService::Center.notify(
      user_id: atom.user_id,
      title: title,
      message: message,
      push_title: title,
      push_body: push_body,
      link: "/atoms/#{atom.id}",
      clients: [ NotificationConstants::Client::MOBILE, NotificationConstants::Client::WEB ],
      operation_id: operation_id,
      operation_type: NotificationConstants::OperationType::AI_RESPONSE,
      operation_status: operation_status,
      data: {
        type: NotificationConstants::NotificationType::ATOM_UPDATED,
        atom_id: atom.id
      },
      send_socket: true,
      send_push: true
    )
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} notify failed for atom #{atom.id}: #{e.message}")
  end

  def perform(atom_id, locale = nil)
    atom = Atom.find(atom_id)
    asset = atom.assets
                .where(format: PROCESSABLE_FORMATS)
                .order(created_at: :desc)
                .first
    if asset.blank?
      recover_missing_asset(atom, locale)
      return
    end

    unless CreditsService.sufficient_credits?(atom.user)
      atom.metadata.failure_reason = AtomConstants::FailureReason::INSUFFICIENT_CREDITS
      atom.update!(status: AtomConstants::Status::FAILED, metadata: atom.metadata)
      self.class.notify_insufficient_credits(atom)
      return
    end

    effective_locale = locale.presence || atom.metadata&.locale.presence

    if asset.format == AssetConstants::AssetFormat::DOC || asset.format == AssetConstants::AssetFormat::IMAGE
      process_document(atom, asset, locale: effective_locale)
    else
      process_audio(atom, asset, locale: effective_locale)
    end
  rescue ActiveRecord::RecordNotFound
    # Atom deleted while queued - nothing to do.
  end

  private

  def recover_missing_asset(atom, locale)
    return if atom.status != AtomConstants::Status::PROCESSING

    effective_locale = locale.presence || atom.metadata&.locale.presence

    if atom.metadata.diarization_queued
      atom.metadata.diarization_queued = false
    end

    has_transcript = Recording::TranscriptService.full_text_for(atom).present? ||
      Array(atom.transcript_segments).any? { |segment| segment.is_a?(Hash) && segment["text"].present? }

    if has_transcript && atom.summary_blocks.blank?
      atom.update!(metadata: atom.metadata)
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, effective_locale)
    else
      atom.update!(status: AtomConstants::Status::COMPLETED, metadata: atom.metadata)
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

  def process_audio(atom, asset, locale: nil)
    diarize_result = if atom.source == AtomConstants::Source::MEETING && !atom.metadata.diarized
      diarize_audio(asset, atom)
    end
    diarized_segments = diarize_result.is_a?(Hash) ? diarize_result[:segments] : diarize_result

    if diarized_segments.present?
      diarized_segments = Atoms::SpeakerVoiceContext.apply_solo_owner_identity(atom, diarized_segments)
      formatted_segments = diarized_segments.map do |segment|
        {
          "speaker" => segment[:speaker],
          "text" => segment[:text],
          "start" => segment[:start_s],
          "end" => segment[:end_s]
        }
      end
      speaker_count = formatted_segments.map { |seg| seg["speaker"] }.uniq.length
      summary_input = formatted_segments.map { |seg| "#{seg['speaker']}: #{seg['text']}" }.join("\n")
      atom.metadata.diarized = true
      record_batch_diarize_transcribe_run(atom, asset, summary_input, diarize_result)
    else
      transcript = transcribe(asset, atom)
      raise "empty transcript" if transcript.blank?

      formatted_segments = [ { "speaker" => SpeechService::SpeakerNamer.for_index(1), "text" => transcript } ]
      speaker_count = 1
      summary_input = transcript
    end

    summary = summarize(atom, summary_input, locale: locale)
    raise "empty summary" if summary.blank?

    parsed = Ai::SummaryParser.parse_for_atom(summary, atom)
    atom.metadata.failure_reason = nil
    atom.metadata.diarization_queued = false
    atom.metadata.reminders = parsed.reminders if parsed.reminders.any?
    atom.metadata.smart_notes = parsed.smart_notes if parsed.smart_notes.any?

    completion = {
      status: AtomConstants::Status::COMPLETED,
      transcript_segments: formatted_segments,
      summary_blocks: [ { "type" => "summary", "text" => parsed.text } ],
      metadata: atom.metadata,
      keywords: parsed.keywords,
      entities: parsed.entities
    }
    completion[:participants_count] = speaker_count if speaker_count > 1
    completion[:title] = parsed.title if parsed.title.present?
    # Meeting atoms carry a recording lifecycle too - complete it so the
    # recording never reads as "processing" after the server transcription.
    if atom.source == AtomConstants::Source::MEETING
      completion[:recording_status] = AtomConstants::RecordingStatus::COMPLETED
    end
    atom.update!(completion)
    update_asset_title_if_present(asset, parsed.title)
    Contacts::SyncService.link_named_people!(atom: atom, names: Array(parsed.entities&.dig("people")))

    notify_completed(atom, locale: locale)
  end

  def diarize_audio(asset, atom)
    return nil unless asset.storage_key.present?

    ext = asset.extension.presence || "bin"
    Dir.mktmpdir("atom-diarize-") do |dir|
      local_path = File.join(dir, "source.#{ext}")
      StorageService::Client.download(asset.storage_key, local_path)
      return nil unless File.exist?(local_path) && File.size(local_path).positive?

      result = SpeechService::Diarizer.diarize_audio_file(
        path: local_path,
        language: atom.metadata.stt_language.presence,
        known_speakers: Atoms::SpeakerVoiceContext.known_speakers_for(atom),
        reference_samples: Atoms::SpeakerVoiceContext.reference_samples_for(atom)
      )
      segments = result.is_a?(Hash) ? result[:segments] : result
      return nil if Atoms::SpeakerVoiceContext.truncated_or_blank_segments?(atom, segments)

      result.is_a?(Hash) ? result : { segments: segments }
    end
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} Inline audio diarization fell back to STT for atom #{atom.id}: #{e.message}")
    nil
  end

  def process_document(atom, asset, locale: nil)
    text = extract_document_text(asset, atom: atom)
    if text.blank?
      ext = asset.extension.presence || File.extname(asset.name.to_s).delete(".").presence || "file"
      atom.metadata.failure_reason = nil
      atom.metadata.document_notice ||= "No readable text could be extracted from this .#{ext} file."
      atom.update!(status: AtomConstants::Status::COMPLETED, metadata: atom.metadata)
      notify_completed(atom, locale: locale)
      return
    end

    asset.update!(extracted_text: text) if asset.respond_to?(:extracted_text=)

    summary = summarize(atom, text, locale: locale)
    raise "empty summary" if summary.blank?

    parsed = Ai::SummaryParser.parse_for_atom(summary, atom)
    atom.metadata.failure_reason = nil
    atom.metadata.reminders = parsed.reminders if parsed.reminders.any?
    atom.metadata.smart_notes = parsed.smart_notes if parsed.smart_notes.any?

    completion = {
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => parsed.text } ],
      metadata: atom.metadata,
      keywords: parsed.keywords,
      entities: parsed.entities
    }
    completion[:title] = parsed.title if parsed.title.present?
    atom.update!(completion)
    update_asset_title_if_present(asset, parsed.title)
    Contacts::SyncService.link_named_people!(atom: atom, names: Array(parsed.entities&.dig("people")))

    notify_completed(atom, locale: locale)
  end

  def extract_document_text(asset, atom: nil)
    self.class.extract_document_text(asset, atom: atom)
  end

  def self.extract_document_text(asset, atom: nil)
    return asset.extracted_text if asset.respond_to?(:extracted_text) && asset.extracted_text.present?
    return nil unless asset.storage_key.present?

    ext = (asset.extension.presence || File.extname(asset.name.to_s).delete(".")).to_s.downcase
    Dir.mktmpdir("atom-doc-") do |dir|
      local_path = File.join(dir, "source.#{ext.presence || 'bin'}")
      StorageService::Client.download(asset.storage_key, local_path)

      if asset.format == AssetConstants::AssetFormat::IMAGE
        ocr_text = Ai::DocumentOcrService.extract(
          path: local_path,
          extension: ext,
          user: atom&.user,
          metadata: {
            AiConstants::RequestMetadata::ATOM_ID => atom&.id,
            AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::ATTACHMENT_OCR
          }.compact
        )
        atom.metadata.document_ocr_used = true if atom && ocr_text.present?
        return ocr_text
      end

      info = File.open(local_path, "rb") do |file|
        DocumentExtractionService.extract_with_info(
          file: file,
          extension: ext,
          content_type: nil
        )
      end

      if info && info[:truncated] && atom
        atom.metadata.document_truncated = true
        atom.metadata.document_notice = "Large document truncated to #{DocumentExtractionService::MAX_CHARS} characters for summarization."
      end

      extracted = info&.dig(:text).to_s
      if ext == "pdf" && extracted.gsub(/\s+/, "").length < 40
        ocr_text = Ai::DocumentOcrService.extract(
          path: local_path,
          extension: ext,
          user: atom&.user,
          metadata: {
            AiConstants::RequestMetadata::ATOM_ID => atom&.id,
            AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::ATTACHMENT_OCR
          }.compact
        )
        if ocr_text.present?
          atom.metadata.document_ocr_used = true if atom
          return ocr_text
        end
      end

      extracted.presence
    end
  rescue StorageService::Error => e
    Rails.logger.warn("#{LOG_PREFIX} Document download failed for asset #{asset.id}: #{e.message}")
    nil
  end

  def update_asset_title_if_present(asset, parsed_title)
    clean_title = parsed_title.to_s.strip
    return if clean_title.blank?

    asset.update!(title: clean_title)
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} Asset title update skipped for #{asset.id}: #{e.message}")
  end

  def transcribe(asset, atom)
    route = SpeechService::Client.batch_transcribe_route
    run = Ai::RunService.start_transcribe(
      user: atom.user,
      provider: route[:provider],
      model: route[:model],
      metadata: {
        AiConstants::RequestMetadata::ATOM_ID => atom.id,
        AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::ASSET_UPLOAD
      }
    )
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    result = fetch_and_transcribe_asset(asset, atom)
    latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round

    if result[:error].present?
      Ai::RunService.finish_transcribe(run, latency_ms: latency_ms, error: result[:error])
      raise "stt error: #{result[:error]}"
    end

    transcript = result[:text].to_s.strip
    audio_seconds = resolve_audio_seconds(atom, asset, result)
    Ai::RunService.finish_transcribe(
      run,
      audio_seconds: audio_seconds,
      transcript_chars: transcript.length,
      latency_ms: latency_ms,
      usage: result[:usage],
      model: result[:model]
    )

    transcript
  end

  def fetch_and_transcribe_asset(asset, atom)
    language = atom.metadata.stt_language.presence
    if asset.storage_key.blank?
      return SpeechService::Client.speech_to_text_from_url(audio_url: asset.url, language: language)
    end

    ext = asset.extension.presence || File.extname(asset.name.to_s).delete(".").presence || "m4a"
    Dir.mktmpdir("atom-stt-") do |dir|
      local_path = File.join(dir, "source.#{ext}")
      StorageService::Client.download(asset.storage_key, local_path)
      return { error: "empty downloaded audio asset" } unless File.exist?(local_path) && File.size(local_path).positive?

      File.open(local_path, "rb") do |audio_file|
        SpeechService::Client.speech_to_text_from_file(audio: audio_file, language: language)
      end
    end
  rescue StorageService::Error => e
    { error: e.message }
  end

  def record_batch_diarize_transcribe_run(atom, asset, summary_input, diarize_result = nil)
    route = SpeechService::Client.diarization_route
    model = diarize_result.is_a?(Hash) ? (diarize_result[:model].presence || route[:model]) : route[:model]
    usage = diarize_result.is_a?(Hash) ? diarize_result[:usage] : nil
    reported_duration = diarize_result.is_a?(Hash) ? diarize_result[:audio_seconds] : nil
    run = Ai::RunService.start_transcribe(
      user: atom.user,
      provider: route[:provider],
      model: model,
      metadata: {
        AiConstants::RequestMetadata::ATOM_ID => atom.id,
        AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::ASSET_UPLOAD
      }
    )
    Ai::RunService.finish_transcribe(
      run,
      audio_seconds: resolve_audio_seconds(atom, asset, { duration_seconds: reported_duration }),
      transcript_chars: summary_input.length,
      usage: usage,
      model: model
    )
  end

  def resolve_audio_seconds(atom, asset, result)
    candidates = [
      atom.duration_secs,
      asset.respond_to?(:duration_secs) ? asset.duration_secs : nil,
      result[:duration_seconds]
    ]
    positive = candidates.find { |val| val.to_f.positive? }
    positive ? positive.to_f : 60.0
  end

  # Summaries run through Ai::RunService so each call is recorded in ai_runs
  # (tokens + Ai::CostCalculator cost).
  def summarize(atom, text, locale: nil)
    result = Ai::RunService.execute_summarize(
      user: atom.user,
      text: text,
      locale: locale,
      timezone: atom.metadata.timezone,
      user_notes: atom.note,
      atom: atom,
      metadata: {
        AiConstants::RequestMetadata::ATOM_ID => atom.id,
        AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::ASSET_UPLOAD
      }
    )
    raise "summarize error: #{result[:error]}" if result[:error].present?

    Ai::Providers::Client.text_from(result).to_s.strip
  end

  def notify_completed(atom, locale: nil)
    NotificationService::Center.atom_ready(
      atom,
      locale: locale,
      operation_id: "atom_asset:#{atom.id}"
    )
  end
end
