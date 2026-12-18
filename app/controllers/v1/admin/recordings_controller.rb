# frozen_string_literal: true

# app/controllers/v1/admin/recordings_controller.rb
class V1::Admin::RecordingsController < V1::ApplicationController
  before_action :set_recording, only: %i[show update update_reprocess discard]
  before_action :set_recording_including_discarded, only: %i[undiscard destroy]

  # GET /v1/admin/recordings
  def index
    filters = index_params
    discarded = filters[:discarded].to_s == "true"
    scope = discarded ? Recording.with_discarded.discarded : Recording.kept
    scope = scope.includes(:user, :atom)

    scope = filter_by_search(scope, filters[:search])
    scope = scope.where(status: filters[:status]) if filters[:status].present?
    scope = scope.where(user_id: filters[:user_id]) if filters[:user_id].present?

    scope = if discarded
      sort(scope, columns: SortConstants::Columns::RECORDING, default_column: :discarded_at)
    else
      sort(scope, columns: SortConstants::Columns::RECORDING)
    end

    pagy, records = pagy(:offset, scope, limit: filters[:limit])
    recording_ids = records.map(&:id)
    transcript_counts = Recording::Transcript.kept.where(recording_id: recording_ids).group(:recording_id).count
    transcript_chars = Recording::Transcript.kept.where(recording_id: recording_ids).group(:recording_id).sum(:char_count)

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::RECORDING_FETCHED),
      **RecordingAdminSerializer.collection_pagy(
        records,
        pagy,
        params: {
          transcript_counts: transcript_counts,
          transcript_chars: transcript_chars
        }
      )
    )
  end

  # GET /v1/admin/recordings/:id
  def show
    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::RECORDING_FETCHED),
      data: RecordingAdminSerializer.record(@recording, params: { include_detail: true })
    )
  end

  # PUT /v1/admin/recordings/:id
  def update
    if @recording.update(recording_update_params)
      render_json_response(
        status_code: 200,
        message: recording_message(MessageService::Recording::RECORDING_UPDATED),
        data: RecordingAdminSerializer.record(@recording, params: { include_detail: true })
      )
    else
      render_json_response(
        status_code: 422,
        message: recording_message(MessageService::Recording::UPDATE_FAILED),
        error: @recording.errors.full_messages.to_sentence
      )
    end
  end

  # POST /v1/admin/recordings/:id/reprocess
  def update_reprocess
    atom = @recording.atom
    transcript = transcript_text_for(atom)
    if atom.nil? || transcript.blank? || atom.summary_blocks.present?
      render_json_response(
        status_code: 422,
        message: recording_message(MessageService::Recording::REPROCESS_NOT_AVAILABLE),
        error: recording_message(MessageService::Recording::REPROCESS_NOT_AVAILABLE)
      )
      return
    end

    atom.metadata.failure_reason = nil
    atom.metadata.diarization_queued = false
    atom.update!(status: AtomConstants::Status::PROCESSING, metadata: atom.metadata)
    resolved_locale = atom.metadata&.locale.presence || I18n.locale.to_s
    Recordings::SummarizeAtomJob.perform_later(atom.id, transcript, resolved_locale)

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::REPROCESS_STARTED),
      data: RecordingAdminSerializer.record(@recording, params: { include_detail: true })
    )
  end

  # POST /v1/admin/recordings/:id/discard
  def discard
    @recording.discard!

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::RECORDING_UPDATED),
      data: RecordingAdminSerializer.record(@recording)
    )
  end

  # POST /v1/admin/recordings/:id/undiscard
  def undiscard
    @recording.undiscard!

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::RECORDING_UPDATED),
      data: RecordingAdminSerializer.record(@recording)
    )
  end

  # DELETE /v1/admin/recordings/:id
  def destroy
    @recording.destroy!

    render_json_response(
      status_code: 200,
      message: recording_message(MessageService::Recording::RECORDING_UPDATED)
    )
  end

  private

  def set_recording
    @recording = Recording.with_discarded.includes(:user, :atom, :transcripts).find(recording_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: recording_message(MessageService::Recording::RECORDING_NOT_FOUND),
      error: recording_message(MessageService::Recording::RECORDING_NOT_FOUND)
    )
  end

  def set_recording_including_discarded
    @recording = Recording.with_discarded.find(recording_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: recording_message(MessageService::Recording::RECORDING_NOT_FOUND),
      error: recording_message(MessageService::Recording::RECORDING_NOT_FOUND)
    )
  end

  def index_params
    params.permit(:discarded, :search, :status, :user_id, :sort_by, :sort_order, :limit, :page)
  end

  def recording_identifier_param
    params.permit(:id)[:id]
  end

  def recording_update_params
    params.require(:recording).permit(:title, :status)
  end

  def transcript_text_for(atom)
    return "" if atom.nil?

    stored_text = Recording::TranscriptService.full_text_for(atom)
    return stored_text if stored_text.present?

    Array(atom.transcript_segments)
      .filter_map { |segment| segment["text"].presence }
      .join("\n\n")
  end

  def filter_by_search(scope, query)
    return scope if query.blank?

    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s.strip)}%"
    scope.left_joins(:user).where(
      "recordings.title ILIKE :search OR users.email ILIKE :search OR users.name ILIKE :search",
      search: pattern
    )
  end

  def recording_message(key, **options)
    MessageService::Recording.t(key, **options)
  end
end
