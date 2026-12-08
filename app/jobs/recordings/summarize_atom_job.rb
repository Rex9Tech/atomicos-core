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
      job.send(:broadcast_atom_updated, atom)
    end
    Rails.logger.error(
      "[RECORDING-SUMMARY] gave up on atom #{job.arguments.first}: #{error.message}"
    )
  end

  def perform(atom_id, transcript = nil, locale = nil)
    atom = Atom.find_by(id: atom_id)
    return if atom.nil?
    # Idempotent: a retried finish (or a second enqueue) never re-summarizes.
    if atom.summary_blocks.present?
      if atom.status != AtomConstants::Status::COMPLETED
        atom.update!(status: AtomConstants::Status::COMPLETED)
        broadcast_atom_updated(atom)
      end
      return
    end

    full_transcript = Recording::TranscriptService.full_text_for(atom).presence || transcript.to_s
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
      broadcast_atom_updated(atom)
      return
    end

    result = Ai::RunService.execute_summarize(
      user: atom.user,
      text: full_transcript,
      locale: locale,
      user_notes: atom.note,
      metadata: { atom_id: atom.id, flow: "recording_finish" }
    )
    summary = Ai::Providers::Client.text_from(result)
    if summary.blank?
      # Raise so ActiveJob retries with backoff instead of dropping the summary.
      raise "empty summary: #{result[:error].presence || 'no response'}"
    end

    parsed = Ai::SummaryParser.parse_for_atom(summary, atom)
    atom.metadata.failure_reason = nil
    atom.metadata.reminders = parsed.reminders if parsed.reminders.any?

    updates = {
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => parsed.text } ],
      metadata: atom.metadata,
      keywords: parsed.keywords,
      entities: parsed.entities
    }
    updates[:title] = parsed.title if parsed.title.present?
    atom.update!(updates)
    notify_completed(atom)
  end

  private

  def broadcast_atom_updated(atom)
    SocketService::Client.broadcast(
      user_id: atom.user_id,
      message: MessageService::Atom.t(MessageService::Atom::ATOM_UPDATED),
      data: {
        type: NotificationConstants::NotificationType::ATOM_UPDATED,
        atom_id: atom.id
      }
    )
  end

  def notify_completed(atom)
    title = atom.title.presence || "Your atom"
    NotificationService::Center.notify(
      user_id: atom.user_id,
      title: "Atom ready",
      message: "\"#{title}\" has finished processing.",
      push_title: "Atom ready",
      push_body: "\"#{title}\" has finished processing.",
      link: "/atoms/#{atom.id}",
      clients: [ NotificationConstants::Client::MOBILE, NotificationConstants::Client::WEB ],
      operation_id: "atom_summary:#{atom.id}",
      operation_type: NotificationConstants::OperationType::AI_RESPONSE,
      operation_status: NotificationConstants::OperationStatus::COMPLETED,
      data: {
        type: NotificationConstants::NotificationType::ATOM_UPDATED,
        atom_id: atom.id
      },
      send_socket: true,
      send_push: true
    )
  rescue StandardError => e
    Rails.logger.warn("[SUMMARIZE-ATOM] completed push failed for atom #{atom.id}: #{e.message}")
  end
end
