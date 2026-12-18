# app/controllers/v1/recordings_controller.rb
class V1::RecordingsController < V1::ApplicationController
  before_action :set_recording, only: [ :show, :update, :create_transcript, :create_segment, :create_finish, :create_reprocess, :create_upload_failed ]

  # POST /v1/recordings - start a recording session
  def create
    title = create_recording_params[:title]

    if title.blank?
      render_json_response(
        status_code: 422,
        message: recording_message(MessageService::Recording::TITLE_REQUIRED),
        error: recording_message(MessageService::Recording::TITLE_PARAMETER_MISSING)
      )
      return
    end

    recording = current_user.recordings.create!(
      title: title,
      status: RecordingConstants::Status::RECORDING,
      started_at: Time.current,
      metadata: Recording::Metadata.new(
        stt_language: SpeechService::MmiLanguage.normalize_bcp47(create_recording_params[:language]),
        contacts: Contacts::SyncService.normalize_contacts(
          create_recording_params[:contacts],
          owner_email: current_user.email
        )
      )
    )

    broadcast_recording_event(
      NotificationConstants::NotificationType::RECORDING_PROCESSING,
      recording,
      message_key: MessageService::Recording::RECORDING_CREATED
    )

    render_json_response(
      status_code: 201,
      message: recording_message(MessageService::Recording::RECORDING_CREATED),
      data: { recording: recording_payload(recording) }
    )
  end

  # GET /v1/recordings/:id - poll current status
  def show
    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::RECORDING_FETCHED),
      data: { recording: recording_payload(@recording) }
    )
  end

  # PATCH /v1/recordings/:id - pause/resume/update
  def update
    if @recording.update(recording_params)
      render_json_response(
        status_code: 200,
        message: recording_message(MessageService::Recording::RECORDING_UPDATED),
        data: { recording: recording_payload(@recording) }
      )
    else
      render_json_response(
        status_code: 422,
        message: recording_message(MessageService::Recording::UPDATE_FAILED),
        error: @recording.errors.full_messages.to_sentence
      )
    end
  end

  # POST /v1/recordings/:id/transcripts - append ordered transcript slices (always-array)
  def create_transcript
    permitted = transcript_params
    sequence_index = permitted[:sequence_index].presence || @recording.transcripts.count
    transcripts = Recording::TranscriptService.append!(
      recording: @recording,
      sequence_index: sequence_index,
      segments: permitted[:segments],
      text: permitted[:text],
      started_at_secs: permitted[:started_at_secs],
      ended_at_secs: permitted[:ended_at_secs]
    )

    if transcripts.empty?
      render_json_response(
        status_code: 422,
        message: recording_message(MessageService::Recording::UPDATE_FAILED),
        error: "Transcript text or segments are required."
      )
      return
    end

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::RECORDING_UPDATED),
      data: {
        recording_id: @recording.id,
        transcripts: transcripts.map do |row|
          { id: row.id, sequence_index: row.sequence_index, char_count: row.char_count }
        end,
        next_sequence_index: transcripts.last.sequence_index + 1,
        total_transcripts: @recording.transcripts.count
      }
    )
  end

  # POST /v1/recordings/:id/segments - registers an uploaded 5-minute audio
  # segment so multi-hour meetings stream audio incrementally to Garage S3.
  def create_segment
    permitted = segment_params
    sequence_index = Integer(permitted[:sequence_index], exception: false)
    if permitted[:asset_id].blank? || sequence_index.nil? || sequence_index.negative?
      render_json_response(
        status_code: 422,
        message: recording_message(MessageService::Recording::SEGMENT_INVALID),
        error: recording_message(MessageService::Recording::SEGMENT_INVALID)
      )
      return
    end

    asset = Asset.kept.find_by(id: permitted[:asset_id])
    if asset.nil? || !asset.owned_by?(current_user)
      render_json_response(
        status_code: 404,
        message: MessageService::Asset.t(MessageService::Asset::NOT_FOUND)
      )
      return
    end

    asset.update!(assetable: @recording) if asset.assetable_id.blank?

    @recording.with_lock do
      @recording.reload
      segments = Array(@recording.metadata.audio_segments).reject do |entry|
        entry["sequence_index"].to_i == sequence_index
      end
      segments << {
        "sequence_index" => sequence_index,
        "asset_id" => asset.id,
        "duration_secs" => permitted[:duration_secs].presence&.to_i,
        "started_at_secs" => permitted[:started_at_secs].presence&.to_i,
        "ended_at_secs" => permitted[:ended_at_secs].presence&.to_i
      }.compact
      segments.sort_by! { |entry| entry["sequence_index"].to_i }

      @recording.metadata.audio_segments = segments
      @recording.save!
    end

    is_final = ActiveModel::Type::Boolean.new.cast(permitted[:is_final])
    if is_final && @recording.atom.present? && !@recording.metadata.segments_finalized
      Atoms::AssembleRecordingSegmentsJob.perform_later(@recording.id, request_locale)
    end

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::SEGMENT_RECORDED),
      data: {
        recording_id: @recording.id,
        segments: @recording.metadata.audio_segments,
        total_segments: @recording.metadata.audio_segments.size
      }
    )
  end

  # POST /v1/recordings/:id/finish - end recording and turn it into an Atom
  def create_finish
    permitted = finish_params
    transcript = permitted[:transcript].to_s.strip
    note = permitted[:note].to_s.strip
    atom = nil
    already_finished = false

    @recording.with_lock do
      @recording.reload
      if @recording.status == RecordingConstants::Status::COMPLETED &&
          @recording.atom.present?
        atom = @recording.atom
        already_finished = true
        next
      end

      ended_at = Time.current
      resolved_stt_language = SpeechService::MmiLanguage.normalize_bcp47(permitted[:language]) ||
        @recording.metadata.stt_language.presence ||
        SpeechService::MmiLanguage.default_for_locale(request_locale)
      if resolved_stt_language.present? && @recording.metadata.stt_language != resolved_stt_language
        @recording.metadata.stt_language = resolved_stt_language
      end

      @recording.update!(
        status: RecordingConstants::Status::PROCESSING,
        ended_at: ended_at,
        duration_secs: permitted[:duration_secs].presence || @recording.duration_secs,
        metadata: @recording.metadata
      )

      atom = @recording.user.atoms.create!(
        title: @recording.title,
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::PROCESSING,
        recording_status: AtomConstants::RecordingStatus::PROCESSING,
        duration_secs: @recording.duration_secs,
        meeting_started_at: @recording.started_at,
        meeting_ended_at: ended_at,
        metadata: Atom::Metadata.new(
          locale: LocaleService.normalize(request_locale),
          stt_language: resolved_stt_language,
          timezone: Current.timezone.presence
        )
      )

      @recording.update!(atom: atom, status: RecordingConstants::Status::COMPLETED)
    end

    if already_finished
      if atom.status == AtomConstants::Status::PROCESSING &&
          atom.summary_blocks.blank? &&
          !atom.metadata.diarization_queued &&
          transcript_text_for(atom).present? &&
          atom.updated_at < 1.minute.ago
        Recordings::SummarizeAtomJob.perform_later(atom.id, nil, request_locale)
      end

      loaded_atom = preload_atom_for_response(atom)
      render_json_response(
        status_code: 200,
        message: recording_message(MessageService::Recording::RECORDING_FINISHED),
        data: {
          recording: recording_payload(@recording),
          atom: AtomSerializer.record_attributes(loaded_atom)
        }
      )
      return
    end

    contacts = permitted[:contacts].presence || @recording.metadata.contacts
    if contacts.present?
      Contacts::SyncService.attach_to_atom!(atom: atom, contacts: contacts)
    end

    has_registered_segments = @recording.metadata.audio_segments.present?
    effective_has_audio = ActiveModel::Type::Boolean.new.cast(permitted[:has_audio]) || has_registered_segments

    apply_recording_content(
      atom,
      transcript: transcript,
      note: note,
      segments: permitted[:segments],
      has_audio: effective_has_audio,
      has_segments: has_registered_segments
    )

    segments_complete = permitted.key?(:segments_complete) ? ActiveModel::Type::Boolean.new.cast(permitted[:segments_complete]) : true
    if has_registered_segments && !@recording.metadata.segments_finalized && segments_complete
      Atoms::AssembleRecordingSegmentsJob.perform_later(@recording.id, request_locale)
    end

    loaded_atom = preload_atom_for_response(atom)
    broadcast_recording_event(
      NotificationConstants::NotificationType::RECORDING_COMPLETED,
      @recording,
      message_key: MessageService::Recording::RECORDING_FINISHED
    )

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::RECORDING_FINISHED),
      data: {
        recording: recording_payload(@recording),
        atom: AtomSerializer.record_attributes(loaded_atom)
      }
    )
  end

  # POST /v1/recordings/:id/reprocess - re-runs the AI summary when it never
  # landed: a provider hiccup that exhausted the job's retries, or a finish
  # where the enqueue was lost. Only meaningful for a finished recording with
  # a transcript and no summary yet (retry is idempotent-safe: the job skips
  # work when a summary already exists).
  def create_reprocess
    atom = @recording.atom
    if atom.nil?
      render_json_response(
        status_code: 422,
        message: recording_message(MessageService::Recording::REPROCESS_NOT_AVAILABLE),
        error: I18n.t(MessageService::Recording::REPROCESS_NOT_AVAILABLE)
      )
      return
    end

    transcript = transcript_text_for(atom)

    if transcript.blank? || atom.summary_blocks.present?
      render_json_response(
        status_code: 422,
        message: recording_message(MessageService::Recording::REPROCESS_NOT_AVAILABLE),
        error: I18n.t(MessageService::Recording::REPROCESS_NOT_AVAILABLE)
      )
      return
    end

    atom.metadata.failure_reason = nil
    atom.metadata.diarization_queued = false
    atom.update!(status: AtomConstants::Status::PROCESSING, metadata: atom.metadata)
    Recordings::SummarizeAtomJob.perform_later(atom.id, transcript, request_locale)

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::REPROCESS_STARTED),
      data: { recording: recording_payload(@recording) }
    )
  end

  # POST /v1/recordings/:id/upload-failed - reports a client audio upload
  # failure (e.g. Cloudflare 413, 422 size/format rejection, or exhausted retries)
  # so admins + owner are alerted and saved transcripts can still summarize.
  def create_upload_failed
    permitted = upload_failed_params
    reason = permitted[:reason].to_s.strip.truncate(240).presence || "Upload failed on device"
    status_code = permitted[:status_code].presence&.to_i
    file_size_bytes = permitted[:file_size_bytes].presence&.to_i

    @recording.metadata.upload_failure_reason = reason
    @recording.metadata.upload_failure_status = status_code
    @recording.metadata.upload_failed_at = Time.current.iso8601
    @recording.metadata.upload_file_size_bytes = file_size_bytes
    @recording.save!

    atom = @recording.atom
    NotificationService::Center.recording_failure_alert(
      user: current_user,
      stage: "upload",
      reason: reason,
      atom: atom,
      recording: @recording,
      status_code: status_code,
      file_size_bytes: file_size_bytes
    )

    if atom.present? &&
        terminal_upload_failure?(permitted, status_code) &&
        atom.status == AtomConstants::Status::PROCESSING &&
        atom.summary_blocks.blank? &&
        transcript_text_for(atom).present?
      atom.metadata.diarization_queued = false
      atom.update!(metadata: atom.metadata)
      Recordings::SummarizeAtomJob.perform_later(atom.id, nil, request_locale)
    end

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::UPLOAD_FAILURE_RECORDED),
      data: { recording: recording_payload(@recording) }
    )
  end

  private

  SEGMENT_COVERAGE_TOLERANCE_SECONDS = 20

  # Folds the device's live transcript (and any note typed during the session)
  # into the finished recording's atom. The AI summary runs in a background
  # job (Recordings::SummarizeAtomJob): a long transcript takes longer to
  # summarize than the mobile client's HTTP timeout, and ending a meeting must
  # never wait on an LLM.
  #
  # When the app sends the speaker-labeled segments collected during the live
  # session they are stored as-is, so the atom transcript keeps its speakers
  # even before any server-side diarization pass runs.
  def apply_recording_content(atom, transcript:, note:, segments: [], has_audio: false, has_segments: false)
    return if atom.nil?

    updates = {}
    updates[:note] = note if note.present?

    Recording::TranscriptService.attach_to_atom!(recording: @recording, atom: atom)

    if @recording.transcripts.exists?
      stored_segments = Recording::TranscriptService.all_segments_for(atom)
      stored_text = Recording::TranscriptService.full_text_for(atom)
      full_transcript = stored_text.presence || transcript
      normalized_segments = stored_segments.presence || normalize_transcript_segments(segments)
    else
      normalized_segments = normalize_transcript_segments(segments)
      Recording::TranscriptService.store_full!(
        recording: @recording,
        atom: atom,
        segments: normalized_segments,
        text: transcript
      )
      full_transcript = Recording::TranscriptService.full_text_for(atom).presence || transcript
    end

    if segments_cover_recording?(normalized_segments, atom.duration_secs)
      updates[:transcript_segments] = normalized_segments
    end
    updates[:transcript_segments] ||= [
      { "speaker" => SpeechService::SpeakerNamer.for_index(1), "text" => full_transcript }
    ] if full_transcript.present?

    # Keep atom.status in "processing" while SummarizeAtomJob, audio upload
    # (including caption-off meetings), or segment assembly/transcription is
    # queued so the UI never prematurely shows "Completed" or a Retry button.
    audio_expected = ActiveModel::Type::Boolean.new.cast(has_audio)
    awaiting_pipeline = full_transcript.present? || has_segments || audio_expected
    updates[:recording_status] = if full_transcript.blank? && (has_segments || audio_expected)
      AtomConstants::RecordingStatus::PROCESSING
    else
      AtomConstants::RecordingStatus::COMPLETED
    end
    updates[:status] = awaiting_pipeline ? AtomConstants::Status::PROCESSING : AtomConstants::Status::COMPLETED

    speakers = Array(updates[:transcript_segments]).filter_map { |segment| segment["speaker"] }.uniq
    verified_count = atom.atom_contacts.kept.count
    best_count = [
      atom.participants_count.to_i,
      (verified_count.positive? ? verified_count + 1 : 0),
      speakers.length
    ].max
    updates[:participants_count] = best_count if best_count > 1

    defer_summary_for_audio = full_transcript.present? &&
      ActiveModel::Type::Boolean.new.cast(has_audio) &&
      !atom.metadata.diarized
    if defer_summary_for_audio
      atom.metadata.diarization_queued = true
      updates[:metadata] = atom.metadata
    end

    atom.update!(updates) if updates.present?

    if full_transcript.present?
      if defer_summary_for_audio
        Recordings::SummarizeFallbackJob.set(wait: 90.seconds).perform_later(atom.id, request_locale)
      else
        job_transcript = atom.transcripts.exists? ? nil : full_transcript
        Recordings::SummarizeAtomJob.perform_later(atom.id, job_transcript, request_locale)
      end
    end
  rescue StandardError => e
    if atom&.metadata&.diarization_queued
      atom.metadata.diarization_queued = false
      atom.update(metadata: atom.metadata)
    end
    Rails.logger.error("[ATOM-RECORDING] Failed to process recording atom #{atom.id}: #{e.message}")
  end

  # Live diarization trails the captions by a window. When its last labelled
  def transcript_text_for(atom)
    return "" if atom.nil?

    stored_text = Recording::TranscriptService.full_text_for(atom)
    return stored_text if stored_text.present?

    Array(atom.transcript_segments)
      .filter_map { |segment| segment["text"].presence }
      .join("\n\n")
  end

  # Live diarization trails the captions by a window. When its last labelled
  # turn stops well short of the recording length the plain transcript is
  # stored instead: a labelled transcript must never drop the tail of a
  # meeting just because a diarization pass was still in flight.
  def segments_cover_recording?(segments, duration_secs)
    return false if segments.blank?

    duration = duration_secs.to_f
    return true if duration <= 0

    last_end = segments.map { |segment| segment["end"].to_f }.max.to_f
    tolerance = [ SEGMENT_COVERAGE_TOLERANCE_SECONDS, duration * 0.15 ].min
    last_end >= duration - tolerance || last_end >= duration * 0.85
  end

  def normalize_transcript_segments(segments)
    Recording::TranscriptService.normalize_segments(segments)
  end

  # The broadcast text must match the event: starting a session used to be
  # announced with the "finished" message.
  def broadcast_recording_event(type, recording, message_key:)
    SocketService::Client.broadcast(
      user_id: current_user.id,
      message: recording_message(message_key),
      data: {
        type: type,
        recording_id: recording.id,
        atom_id: recording.atom_id,
        silent: true
      }
    )
  end

  def set_recording
    @recording = current_user.recordings.find(params.permit(:id)[:id])
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: recording_message(MessageService::Recording::RECORDING_NOT_FOUND)
    )
  end

  def recording_payload(recording)
    RecordingSerializer.new(recording).serializable_hash[:data][:attributes]
  end

  def preload_atom_for_response(atom)
    Atom.includes(:recording, :assets, atom_contacts: { contact: :linked_user }).find(atom.id)
  end

  def create_recording_params
    params.permit(:title, :language, contacts: [ :email, :name, :rsvp_status, :is_current_user ])
  end

  def transcript_params
    params.permit(:sequence_index, :text, :started_at_secs, :ended_at_secs, segments: [ :speaker, :text, :start, :end ])
  end

  def finish_params
    params.permit(
      :transcript, :note, :duration_secs, :has_audio, :segments_complete, :language,
      segments: [ :speaker, :text, :start, :end ],
      contacts: [ :email, :name, :rsvp_status, :is_current_user ]
    )
  end

  def segment_params
    params.permit(:asset_id, :sequence_index, :duration_secs, :started_at_secs, :ended_at_secs, :is_final)
  end

  TERMINAL_UPLOAD_STATUSES = [ 403, 404, 413, 422 ].freeze

  def terminal_upload_failure?(permitted, status_code)
    TERMINAL_UPLOAD_STATUSES.include?(status_code) ||
      ActiveModel::Type::Boolean.new.cast(permitted[:terminal]) == true
  end

  def upload_failed_params
    params.permit(:reason, :status_code, :file_size_bytes, :duration_secs, :terminal)
  end

  def recording_params
    params.require(:recording).permit(:title, :status, :duration_secs)
  end

  def recording_message(key, **options)
    MessageService::Recording.t(key, **options)
  end
end
