# app/controllers/v1/atoms_controller.rb
class V1::AtomsController < V1::ApplicationController
  before_action :set_atom, only: [ :show, :update, :destroy, :read_assets, :create_asset, :destroy_asset, :speaker_suggestions ]

  # GET /v1/atoms
  def index
    atoms = current_user.atoms.recent
    atoms = atoms.where(status: params[:status]) if params[:status].present?
    atoms = atoms.where(source: params[:source]) if params[:source].present?
    atoms = atoms.in_category(params[:category_id]) if params[:category_id].present?
    atoms = atoms.where("title ILIKE ?", "%#{params[:search]}%") if params[:search].present?
    pagy, records = pagy(:offset, atoms, limit: params[:limit])

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOMS_FETCHED),
      **AtomSerializer.collection_pagy(records, pagy)
    )
  end

  # GET /v1/atoms/:id
  def show
    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_FETCHED),
      data: { atom: atom_payload(@atom) }
    )
  end

  # POST /v1/atoms
  def create
    atom = current_user.atoms.new(sanitized_atom_params)
    atom.source = AtomConstants::Source::NOTE if atom.source.blank?

    if atom.save
      broadcast_atom_event(
        NotificationConstants::NotificationType::ATOM_UPDATED,
        atom
      )

      render_json_response(
        status_code: 201,
        message: atom_message(MessageService::Atom::ATOM_CREATED),
        data: { atom: atom_payload(atom) }
      )
    else
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::CREATE_FAILED),
        error: atom.errors.full_messages.to_sentence
      )
    end
  end

  # PATCH/PUT /v1/atoms/:id
  def update
    if @atom.update(sanitized_atom_params)
      broadcast_atom_event(
        NotificationConstants::NotificationType::ATOM_UPDATED,
        @atom
      )

      render_json_response(
        status_code: 200,
        message: atom_message(MessageService::Atom::ATOM_UPDATED),
        data: { atom: atom_payload(@atom) }
      )
    else
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::UPDATE_FAILED),
        error: @atom.errors.full_messages.to_sentence
      )
    end
  end

  # DELETE /v1/atoms/:id (soft discard)
  def destroy
    @atom.discard!

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_DELETED)
    )
  end

  # POST /v1/atoms/from-note
  def create_from_note
    note = params[:note]

    if note.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::NOTE_REQUIRED),
        error: atom_message(MessageService::Atom::NOTE_PARAMETER_MISSING)
      )
      return
    end

    atom = current_user.atoms.create!(
      title: params[:title].presence || note.to_s.truncate(50),
      source: AtomConstants::Source::NOTE,
      note: note,
      status: AtomConstants::Status::COMPLETED,
      category_id: resolved_category_id
    )

    broadcast_atom_event(
      NotificationConstants::NotificationType::ATOM_UPDATED,
      atom
    )

    render_json_response(
      status_code: 201,
      message: atom_message(MessageService::Atom::ATOM_CREATED),
      data: { atom: atom_payload(atom) }
    )
  end

  # POST /v1/atoms/from-url
  def create_from_url
    url = params[:url]

    if url.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::URL_REQUIRED),
        error: atom_message(MessageService::Atom::URL_PARAMETER_MISSING)
      )
      return
    end

    atom = current_user.atoms.create!(
      title: params[:title].presence || atom_message(MessageService::Atom::DEFAULT_URL_TITLE),
      source: AtomConstants::Source::URL,
      status: AtomConstants::Status::DRAFT,
      metadata: { url: url },
      category_id: resolved_category_id
    )

    process_url_content(atom, url)

    broadcast_atom_event(
      NotificationConstants::NotificationType::ATOM_UPDATED,
      atom
    )

    render_json_response(
      status_code: 201,
      message: atom_message(MessageService::Atom::ATOM_CREATED),
      data: { atom: atom_payload(atom) }
    )
  end

  # POST /v1/atoms/from-asset
  def create_from_asset
    asset = Asset.find_by(id: params[:asset_id])

    if asset.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::ASSET_REQUIRED),
        error: atom_message(MessageService::Atom::ASSET_NOT_FOUND)
      )
      return
    end

    atom = current_user.atoms.create!(
      title: params[:title].presence || asset_title_for(asset),
      source: AtomConstants::Source::ASSET,
      status: AtomConstants::Status::DRAFT,
      duration_secs: asset.duration_secs,
      category_id: resolved_category_id,
      metadata: { "stt_language" => params[:language].presence }.compact
    )
    asset.update!(assetable: atom)

    # Audio processing runs in a job (with retries + a completion broadcast):
    # the provider can 503/429 transiently, and doing it inline made uploads
    # hang ~12s and skip silently when the call failed.
    if asset.format == AssetConstants::AssetFormat::AUDIO
      # AI processing (transcript + summary) consumes credits, like chat.
      unless CreditsService.charge_meeting_summary(
        user: current_user,
        metadata: { "atom_id" => atom.id, "flow" => "asset_upload" }
      )
        render_json_response(
          status_code: 422,
          message: atom_message(MessageService::Atom::INSUFFICIENT_CREDITS),
          error: atom_message(MessageService::Atom::INSUFFICIENT_CREDITS),
          data: { insufficient_credits: true, credits: current_user.reload.credits }
        )
        return
      end

      atom.update!(status: AtomConstants::Status::PROCESSING)
      Atoms::ProcessAssetContentJob.perform_later(atom.id, request_summary_locale)
    end

    broadcast_atom_event(
      NotificationConstants::NotificationType::ATOM_UPDATED,
      atom
    )

    render_json_response(
      status_code: 201,
      message: atom_message(MessageService::Atom::ATOM_CREATED),
      data: { atom: atom_payload(atom) }
    )
  end

  # POST /v1/atoms/from-share
  def create_from_share
    text = params[:text]
    url = params[:url]

    if text.blank? && url.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::SHARE_REQUIRED),
        error: atom_message(MessageService::Atom::SHARE_PARAMETER_MISSING)
      )
      return
    end

    atom = current_user.atoms.create!(
      title: params[:title].presence ||
             text.to_s.truncate(50).presence ||
             atom_message(MessageService::Atom::DEFAULT_SHARE_TITLE),
      source: AtomConstants::Source::SHARE,
      note: text.presence,
      status: AtomConstants::Status::DRAFT,
      metadata: { url: url }.compact,
      category_id: resolved_category_id
    )

    broadcast_atom_event(
      NotificationConstants::NotificationType::ATOM_UPDATED,
      atom
    )

    render_json_response(
      status_code: 201,
      message: atom_message(MessageService::Atom::ATOM_CREATED),
      data: { atom: atom_payload(atom) }
    )
  end

  # GET /v1/atoms/:id/assets
  def read_assets
    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ASSETS_FETCHED),
      data: { assets: @atom.assets.map { |a| AssetSerializer.new(a).serializable_hash[:data][:attributes] } }
    )
  end

  # GET /v1/atoms/:id/speaker-suggestions
  # Uses AI to extract real speaker names or clear roles directly from the
  # atom's transcript (Burmese or English) and caches them on metadata.
  def speaker_suggestions
    cached = @atom.metadata["suggested_speakers"]
    if cached.is_a?(Array) && params[:refresh] != "true"
      render_json_response(
        status_code: 200,
        message: "OK",
        data: { suggestions: cached }
      )
      return
    end

    transcript_text = Array(@atom.transcript_segments).filter_map do |seg|
      seg.is_a?(Hash) ? (seg["text"] || seg["content"]).to_s.strip : seg.to_s.strip
    end.reject(&:blank?).join("\n").truncate(6_000)

    if transcript_text.blank?
      render_json_response(status_code: 200, message: "OK", data: { suggestions: [] })
      return
    end

    prompt = <<~PROMPT.strip
      Read the following transcript and extract ONLY the real person names or clear speaker roles (e.g., Host, Commentator, Interviewer, Doctor, or actual names of people speaking or directly addressed) of the people speaking in this conversation.
      Rules:
      - Match the language of the transcript (Burmese or English).
      - NEVER include generic labels like "Speaker 1", team names, leagues, companies, or random words.
      - Return ONLY a valid JSON array of up to 5 short strings, e.g. ["John", "Sarah"] or ["Commentator"]. If no clear names or roles are present, return [].
    PROMPT

    result = Ai::Providers::Client.chat(
      provider: AiConstants::Provider::DEFAULT,
      messages: [
        { role: AiConstants::ChatRole::SYSTEM, content: prompt },
        { role: AiConstants::ChatRole::USER, content: "Title: #{@atom.title}\n\nTranscript:\n#{transcript_text}" }
      ],
      temperature: 0.1,
      max_tokens: 200
    )

    suggestions = []
    if result[:error].blank?
      raw = Ai::Providers::Client.text_from(result).to_s.strip
      raw = raw.gsub(/\A```(?:json)?\s*|\s*```\z/, "")
      parsed = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        []
      end
      if parsed.is_a?(Array)
        suggestions = parsed
                      .map { |s| s.to_s.strip }
                      .reject { |s| s.length < 2 || s.length > 32 || s.match?(/\Aspeaker(\s*\d+)?\z/i) }
                      .uniq { |s| s.downcase }
                      .first(5)
      end
      @atom.update(metadata: (@atom.metadata || {}).merge("suggested_speakers" => suggestions))
    end

    render_json_response(
      status_code: 200,
      message: "OK",
      data: { suggestions: suggestions }
    )
  end

  # POST /v1/atoms/:id/assets (attach an existing uploaded asset)
  def create_asset
    asset = Asset.find_by(id: params[:asset_id])

    if asset.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::ASSET_REQUIRED),
        error: atom_message(MessageService::Atom::ASSET_NOT_FOUND)
      )
      return
    end

    asset.update!(assetable: @atom)

    # The atom mirrors its source recording's real length. This also heals
    # durations reported by older clients, which sent the wall-clock timer
    # (longer than the captured audio whenever background chunks were lost).
    if asset.format == AssetConstants::AssetFormat::AUDIO &&
       asset.type != AssetConstants::AssetType::ATTACHMENT &&
       asset.duration_secs.present? &&
       @atom.duration_secs != asset.duration_secs
      @atom.update!(duration_secs: asset.duration_secs)
    end

    # Caption-off meetings arrive as audio only: transcribe + summarize from
    # the uploaded audio (same as the upload flow) so they still get a summary.
    maybe_queue_recording_audio_processing(asset)

    broadcast_atom_event(
      NotificationConstants::NotificationType::ASSET_PROCESSED,
      @atom
    )

    render_json_response(
      status_code: 201,
      message: atom_message(MessageService::Atom::ASSET_ATTACHED),
      data: { asset: AssetSerializer.new(asset).serializable_hash[:data][:attributes] }
    )
  end

  # DELETE /v1/atoms/:id/assets/:asset_id
  def destroy_asset
    asset = @atom.assets.find(params[:asset_id])
    asset.destroy!

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ASSET_DETACHED)
    )
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: atom_message(MessageService::Atom::ASSET_NOT_FOUND)
    )
  end

  private

  def set_atom
    @atom = current_user.atoms.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: atom_message(MessageService::Atom::ATOM_NOT_FOUND)
    )
  end

  # Asset-backed atoms: `asset.name` is the storage key
  # ("user/<uuid>/general_new_recording_15_1792388185.m4a"), which made atom
  # titles show raw S3 paths. Derive a readable title from the filename and
  # fall back to a localized generic one.
  def asset_title_for(asset)
    raw = asset.title.presence || asset.name.to_s
    base = File.basename(raw).sub(/\.[A-Za-z0-9]{1,5}\z/, "")
    prefix = asset.type.to_s
    base = base.sub(/\A#{Regexp.escape(prefix)}_/, "") if prefix.present?
    base = base.sub(/_\d{6,}\z/, "")
    human = base.tr("_-", " ").squish

    if human.present?
      human.titleize.truncate(50)
    elsif asset.format.to_s == AssetConstants::AssetFormat::AUDIO
      atom_message(MessageService::Atom::DEFAULT_AUDIO_TITLE)
    else
      prefix.titleize.presence || atom_message(MessageService::Atom::DEFAULT_AUDIO_TITLE)
    end
  end

  # Caption-off meetings reach the server as audio without a transcript. When
  # the recording's audio lands and the atom still has no transcript/summary,
  # transcribe + summarize it exactly like an uploaded audio atom (charges one
  # meeting-summary credit; skipped when the user cannot afford it).
  def maybe_queue_recording_audio_processing(asset)
    return unless @atom.source == AtomConstants::Source::MEETING
    return unless asset.format == AssetConstants::AssetFormat::AUDIO
    return unless asset.type != AssetConstants::AssetType::ATTACHMENT

    transcript_ready = @atom.transcript_segments.to_a.any? || @atom.summary_blocks.to_a.any?

    # Caption-off meetings arrive as audio only: transcribe + summarize from
    # the uploaded audio (same as the upload flow) so they still get a summary.
    unless transcript_ready
      return if @atom.metadata["server_stt_queued"]

      unless CreditsService.charge_meeting_summary(
        user: @atom.user,
        metadata: { "atom_id" => @atom.id, "flow" => "recording_audio" }
      )
        Rails.logger.info("[CREDITS] skipping server STT for atom #{@atom.id}: insufficient credits")
        return
      end

      @atom.update!(
        status: AtomConstants::Status::PROCESSING,
        recording_status: AtomConstants::RecordingStatus::PROCESSING,
        metadata: @atom.metadata.merge("server_stt_queued" => true)
      )
      Atoms::ProcessAssetContentJob.perform_later(@atom.id, request_summary_locale)
      return
    end

    # Caption-on meetings already carry a transcript; upgrade it with real
    # speaker diarization from the same audio. The live pipeline diarizes
    # slightly behind the audio (its tail can be missing) and short
    # recordings fall back to unlabelled text, so the atom is re-diarized
    # from the complete recording.
    return if @atom.metadata["diarized"].present? || @atom.metadata["diarization_queued"].present?

    @atom.update!(metadata: @atom.metadata.merge("diarization_queued" => true))
    Atoms::DiarizeTranscriptJob.perform_later(@atom.id)
  end

  def atom_payload(atom)
    AtomSerializer.new(atom).serializable_hash[:data][:attributes].merge(
      assets: atom.assets.map { |a| AssetSerializer.new(a).serializable_hash[:data][:attributes] }
    )
  end

  def broadcast_atom_event(type, atom)
    SocketService::Client.broadcast(
      user_id: current_user.id,
      message: atom_message(MessageService::Atom::ATOM_UPDATED),
      data: { type: type, atom_id: atom.id }
    )
  end

  # Best-effort synchronous fetch + AI summarize for URL imports. Rescued so a
  # slow/unreachable URL never blocks the atom from being created (stays draft).
  def process_url_content(atom, url)
    content = ContentFetchService.fetch(url)
    return if content.error.present?

    source_text = [ content.title, content.description, content.text ].compact_blank.join("\n\n")
    return if source_text.blank?

    summary = summarize_text(atom, source_text)
    return if summary.blank?

    parsed = Ai::SummaryParser.parse(summary)
    note_content = [ content.title, content.description ].compact_blank.join("\n\n")

    atom.update!(
      title: parsed.title.presence || content.title.presence || atom.title,
      status: AtomConstants::Status::COMPLETED,
      note: note_content.presence,
      summary_blocks: [ { "type" => "summary", "text" => parsed.text } ],
      next_meeting_at: parsed.next_meeting_at,
      metadata: atom.metadata.merge("content" => source_text.truncate(20_000))
    )
  rescue StandardError => e
    Rails.logger.error("[ATOM-URL] Failed to process URL for atom #{atom.id}: #{e.message}")
  end

  # Runs through Ai::RunService so each summary is recorded in ai_runs
  # (tokens + Ai::CostCalculator cost).
  def summarize_text(atom, text)
    result = Ai::RunService.execute_summarize(
      user: atom.user,
      text: text,
      locale: request_summary_locale,
      metadata: { atom_id: atom.id, flow: "url_import" }
    )

    return "" if result[:error].present?

    Ai::Providers::Client.text_from(result)
  rescue StandardError
    ""
  end

  def request_summary_locale
    (request.headers["X-Locale"].presence ||
      request.headers["Accept-Language"].presence ||
      I18n.locale).to_s
  end

  def atom_params
    params.require(:atom).permit(
      :title, :source, :status, :duration_secs, :participants_count, :note, :recording_status, :category_id, :meeting_at,
      summary_blocks: [], transcript_segments: [ :speaker, :text, :start, :end ], metadata: {}
    )
  end

  # Category changes must point at one of the CURRENT USER's own categories —
  # a foreign or unknown id clears the field instead of leaking a reference
  # into another user's list. Accepts an explicit null to clear.
  #
  # meeting_at accepts an ISO-8601 string (parsed to the app timezone) or an
  # explicit null to clear; an unparsable value clears rather than 500-ing.
  def sanitized_atom_params
    attrs = atom_params
    if attrs.key?(:category_id)
      attrs[:category_id] = current_user.categories.find_by(id: attrs[:category_id])&.id
    end
    if attrs.key?(:meeting_at)
      raw = attrs[:meeting_at].to_s
      attrs[:meeting_at] =
        if raw.blank?
          nil
        else
          begin
            Time.zone.parse(raw)
          rescue ArgumentError
            nil
          end
        end
    end
    attrs
  end

  # Resolves the optional category_id param to one of the CURRENT USER's kept
  # categories (invalid or foreign ids simply leave the atom uncategorized
  # instead of 500-ing).
  def resolved_category_id
    raw = params[:category_id].presence
    return nil if raw.blank?

    current_user.categories.find_by(id: raw)&.id
  end

  def atom_message(key, **options)
    MessageService::Atom.t(key, **options)
  end
end
