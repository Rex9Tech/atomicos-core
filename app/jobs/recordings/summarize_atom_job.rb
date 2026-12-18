# app/jobs/recordings/summarize_atom_job.rb
#
# Generates the AI summary for a finished recording's atom. Runs in the
# background: a long recording (10+ minutes) produces a transcript whose
# summary takes longer than the mobile client's HTTP timeout, so doing this
# inline made "End recording" fail on the device even though the atom had
# already been created.
class Recordings::SummarizeAtomJob < ApplicationJob
  queue_as :ai

  # Provider hiccups (429 rate limits, 503 spikes) recover on their own; a
  # summary must not be dropped just because a single call failed. After all
  # retries are exhausted, mark the atom failed so the client can offer Retry.
  retry_on StandardError, wait: 60.seconds, attempts: 5 do |job, error|
    atom = Atom.find_by(id: job.arguments.first)
    if atom
      atom.update(status: AtomConstants::Status::FAILED)
      job.send(:notify_failed, atom)
    end
    Rails.error.report(
      error,
      handled: true,
      context: {
        job: job.class.name,
        stage: "summarization",
        atom_id: job.arguments.first,
        recording_id: atom&.recording&.id
      }.compact
    )
    Rails.logger.error(
      "[RECORDING-SUMMARY] gave up on atom #{job.arguments.first}: #{error.message}"
    )
  end

  def perform(atom_id, transcript = nil, locale = nil, force: false)
    atom = Atom.find_by(id: atom_id)
    return if atom.nil?
    # Idempotent: a retried finish (or a second enqueue) never re-summarizes,
    # unless late-arriving audio explicitly forces replacement of a partial summary.
    if atom.summary_blocks.present? && !force
      if atom.status != AtomConstants::Status::COMPLETED
        atom.update!(status: AtomConstants::Status::COMPLETED)
        broadcast_atom_updated(atom)
      end
      return
    end

    full_transcript = transcript_input_for(atom, transcript)
    if full_transcript.blank?
      atom.update!(status: AtomConstants::Status::COMPLETED)
      broadcast_atom_updated(atom)
      return
    end

    # Guard against queueing summarization when the user has zero credits.
    # Actual token-based deduction runs on completion inside Ai::RunService.
    unless CreditsService.sufficient_credits?(atom.user)
      Rails.logger.info(
        "[RECORDING-SUMMARY] skipping atom #{atom.id}: insufficient credits"
      )
      atom.metadata.failure_reason = AtomConstants::FailureReason::INSUFFICIENT_CREDITS
      atom.update!(status: AtomConstants::Status::FAILED, metadata: atom.metadata)
      notify_insufficient_credits(atom)
      return
    end

    effective_locale = locale.presence || atom.metadata&.locale.presence

    result = Ai::RunService.execute_summarize(
      user: atom.user,
      text: combine_with_attachments(full_transcript, atom),
      locale: effective_locale,
      timezone: atom.metadata.timezone,
      user_notes: atom.note,
      contacts: verified_contact_names(atom),
      atom: atom,
      metadata: {
        AiConstants::RequestMetadata::ATOM_ID => atom.id,
        AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::RECORDING_FINISH
      }
    )
    summary = Ai::Providers::Client.text_from(result)
    if summary.blank?
      # Raise so ActiveJob retries with backoff instead of dropping the summary.
      raise "empty summary: #{result[:error].presence || 'no response'}"
    end

    parsed = Ai::SummaryParser.parse_for_atom(summary, atom)
    atom.metadata.failure_reason = nil
    atom.metadata.reminders = parsed.reminders if parsed.reminders.any?
    atom.metadata.smart_notes = parsed.smart_notes if parsed.smart_notes.any?
    has_audio_asset = atom.assets
                          .where(format: AssetConstants::AssetFormat::AUDIO)
                          .where.not(type: AssetConstants::AssetType::ATTACHMENT)
                          .exists?
    atom.metadata.summarized_without_audio =
      atom.source == AtomConstants::Source::MEETING && !atom.metadata.diarized && !has_audio_asset

    updates = {
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => parsed.text } ],
      metadata: atom.metadata,
      keywords: parsed.keywords,
      entities: parsed.entities
    }
    updates[:title] = parsed.title if parsed.title.present?
    atom.update!(updates)
    Contacts::SyncService.link_named_people!(atom: atom, names: Array(parsed.entities&.dig("people")))
    Atoms::AutoCategorizer.assign!(atom)
    self.class.notify_completed(atom, locale: effective_locale)
  end

  def self.notify_completed(atom, locale: nil)
    NotificationService::Center.atom_ready(
      atom,
      locale: locale,
      operation_id: "atom_summary:#{atom.id}"
    )
  end

  def self.notify_summary_status(atom, title:, message:, push_title:, push_body:, status:)
    NotificationService::Center.notify(
      user_id: atom.user_id,
      title: title,
      message: message,
      push_title: push_title,
      push_body: push_body,
      link: "/atoms/#{atom.id}",
      clients: [ NotificationConstants::Client::MOBILE, NotificationConstants::Client::WEB ],
      operation_id: "atom_summary:#{atom.id}",
      operation_type: NotificationConstants::OperationType::AI_RESPONSE,
      operation_status: status,
      data: {
        type: NotificationConstants::NotificationType::ATOM_UPDATED,
        atom_id: atom.id
      },
      send_socket: true,
      send_push: true
    )
  rescue StandardError => e
    Rails.logger.warn("[SUMMARIZE-ATOM] notify failed for atom #{atom.id}: #{e.message}")
  end

  private

  def combine_with_attachments(full_transcript, atom)
    attachment_texts = atom.assets.kept.filter_map do |asset|
      content = asset.extracted_text.to_s.strip
      next if content.blank?

      label = Asset.clean_title(asset.title.presence || asset.name, type: asset.type, format: asset.format, storage_key: asset.storage_key)
      "[Attached file: #{label}]\n#{content.truncate(8_000)}"
    end
    return full_transcript if attachment_texts.empty?

    "#{full_transcript}\n\n---\nSupporting attached files:\n#{attachment_texts.join("\n\n")}"
  end

  def verified_contact_names(atom)
    atom.atom_contacts.includes(contact: :linked_user).filter_map do |atom_contact|
      contact = atom_contact.contact
      next if contact.nil? || contact.discarded?

      contact.resolved_display_name.to_s.strip.presence
    end.uniq(&:downcase)
  end

  def transcript_input_for(atom, fallback_transcript)
    if atom.metadata.diarized && atom.transcript_segments.present?
      labelled = atom.transcript_segments.filter_map do |segment|
        next unless segment.is_a?(Hash)

        text = segment["text"].to_s.strip
        next if text.blank?

        speaker = segment["speaker"].to_s.strip
        speaker.present? ? "#{speaker}: #{text}" : text
      end.join("\n")
      return labelled if labelled.present?
    end

    Recording::TranscriptService.full_text_for(atom).presence ||
      fallback_transcript.to_s.presence ||
      Array(atom.transcript_segments).filter_map do |segment|
        segment.is_a?(Hash) ? segment["text"].to_s.strip.presence : nil
      end.join("\n\n")
  end

  def broadcast_atom_updated(atom)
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

  def notify_insufficient_credits(atom)
    NotificationService::Center.with_user_locale(atom.user, locale: atom.metadata&.locale) do
      title = atom.title.presence || MessageService::Notification.t(MessageService::Notification::ATOM_DEFAULT_TITLE_MEETING)
      heading = MessageService::Notification.t(MessageService::Notification::ATOM_INSUFFICIENT_CREDITS_TITLE)
      body = MessageService::Notification.t(MessageService::Notification::ATOM_INSUFFICIENT_CREDITS_SUMMARY_BODY, title: title)
      self.class.notify_summary_status(
        atom,
        title: heading,
        message: body,
        push_title: heading,
        push_body: body,
        status: NotificationConstants::OperationStatus::FAILED
      )
    end
  end

  def notify_failed(atom)
    NotificationService::Center.with_user_locale(atom.user, locale: atom.metadata&.locale) do
      title = atom.title.presence || MessageService::Notification.t(MessageService::Notification::ATOM_DEFAULT_TITLE_MEETING)
      heading = MessageService::Notification.t(MessageService::Notification::ATOM_SUMMARY_FAILED_TITLE)
      self.class.notify_summary_status(
        atom,
        title: heading,
        message: MessageService::Notification.t(MessageService::Notification::ATOM_SUMMARY_FAILED_BODY, title: title),
        push_title: heading,
        push_body: MessageService::Notification.t(MessageService::Notification::ATOM_SUMMARY_FAILED_PUSH_BODY, title: title),
        status: NotificationConstants::OperationStatus::FAILED
      )
    end
  end
end
