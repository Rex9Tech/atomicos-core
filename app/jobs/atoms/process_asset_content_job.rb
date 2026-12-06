# app/jobs/atoms/process_asset_content_job.rb
#
# Transcribes + summarizes an atom's uploaded audio, then marks it completed
# and broadcasts, so every client refreshes. Runs OFF the upload request:
# the provider can 503/429 transiently, and the old inline path skipped
# processing silently when that happened (testers saw atoms with no summary
# or transcript at all).
class Atoms::ProcessAssetContentJob < ApplicationJob
  LOG_PREFIX = "[ATOM-ASSET]".freeze

  queue_as :ai

  # Transcription + summarization are provider calls that usually recover on
  # their own (503/429 windows roll within a minute): retry on a short fixed
  # cadence, then surface the failure on the atom.
  retry_on StandardError, wait: 20.seconds, attempts: 5 do |job, error|
    atom = Atom.find_by(id: job.arguments.first)
    atom&.update(status: AtomConstants::Status::FAILED)
    Rails.logger.error(
      "#{LOG_PREFIX} Gave up on atom #{job.arguments.first}: #{error.message}"
    )
  end

  def perform(atom_id, locale = nil)
    atom = Atom.find(atom_id)
    asset = atom.assets
                .where(format: AssetConstants::AssetFormat::AUDIO)
                .order(created_at: :desc)
                .first
    return if asset.blank?

    transcript = transcribe(asset, atom)
    raise "empty transcript" if transcript.blank?

    summary = summarize(atom, transcript, locale: locale)
    raise "empty summary" if summary.blank?

    parsed = Ai::SummaryParser.parse_for_atom(summary, atom)
    atom.metadata.reminders = parsed.reminders if parsed.reminders.any?

    completion = {
      status: AtomConstants::Status::COMPLETED,
      transcript_segments: [ { "speaker" => SpeechService::SpeakerNamer.for_index(1), "text" => transcript } ],
      summary_blocks: [ { "type" => "summary", "text" => parsed.text } ],
      metadata: atom.metadata,
      keywords: parsed.keywords,
      entities: parsed.entities
    }
    completion[:title] = parsed.title if parsed.title.present?
    # Meeting atoms carry a recording lifecycle too — complete it so the
    # recording never reads as "processing" after the server transcription.
    if atom.source == AtomConstants::Source::MEETING
      completion[:recording_status] = AtomConstants::RecordingStatus::COMPLETED
    end
    atom.update!(completion)
    Atoms::SendFollowUpPushJob.schedule_for(atom)

    broadcast(atom)
    notify_completed(atom)

    # The transcript above is unlabelled; upgrade it with speaker turns from
    # the same audio now that it is stored server-side.
    Atoms::DiarizeTranscriptJob.perform_later(atom.id)
  rescue ActiveRecord::RecordNotFound
    # Atom deleted while queued — nothing to do.
  end

  private

  def transcribe(asset, atom)
    route = SpeechService::Client.live_transcribe_route
    run = Ai::RunService.start_transcribe(
      user: atom.user,
      provider: route[:provider],
      model: route[:model],
      metadata: { "atom_id" => atom.id, "flow" => "asset_upload" }
    )
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    result = SpeechService::Client.speech_to_text_from_url(
      audio_url: asset.url,
      language: atom.metadata.stt_language.presence
    )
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
      latency_ms: latency_ms
    )

    transcript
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
      metadata: { atom_id: atom.id, flow: "asset_upload" }
    )
    raise "summarize error: #{result[:error]}" if result[:error].present?

    Ai::Providers::Client.text_from(result).to_s.strip
  end

  def broadcast(atom)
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
      operation_id: "atom_asset:#{atom.id}",
      operation_type: NotificationConstants::OperationType::AI_RESPONSE,
      operation_status: NotificationConstants::OperationStatus::COMPLETED,
      data: {
        type: NotificationConstants::NotificationType::ATOM_UPDATED,
        atom_id: atom.id
      },
      send_push: true
    )
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} completed push failed for atom #{atom.id}: #{e.message}")
  end
end
