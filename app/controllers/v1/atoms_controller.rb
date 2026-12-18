# app/controllers/v1/atoms_controller.rb
class V1::AtomsController < V1::ApplicationController
  before_action :set_atom, only: [
    :show, :update, :destroy, :read_assets, :create_asset, :destroy_asset,
    :read_speaker_suggestions, :update_assign_speaker, :update_confirm_reminders,
    :update_reminder, :create_follow_up_draft, :create_share, :destroy_share
  ]

  # GET /v1/atoms
  def index
    filters = index_params
    atoms = current_user.atoms.includes(:recording, :assets, atom_contacts: { contact: :linked_user }).recent
    atoms = atoms.where(status: filters[:status]) if filters[:status].present?
    atoms = atoms.where(source: filters[:source]) if filters[:source].present?
    atoms = atoms.in_category(filters[:category_id]) if filters[:category_id].present?
    if filters[:search].present?
      escaped = ActiveRecord::Base.sanitize_sql_like(filters[:search].to_s)
      atoms = atoms.where("title ILIKE ?", "%#{escaped}%")
    end
    pagy, records = pagy(:offset, atoms, limit: filters[:limit])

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
      attach_optional_contacts(atom)
      broadcast_atom_event(
        NotificationConstants::NotificationType::ATOM_UPDATED,
        atom
      )

      render_json_response(
        status_code: 201,
        message: atom_message(MessageService::Atom::ATOM_CREATED),
        data: { atom: atom_payload(reload_atom_associations(atom)) }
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
    attrs = sanitized_atom_params
    if @atom.source == AtomConstants::Source::MEETING
      attrs = attrs.except(:meeting_started_at, :meeting_ended_at)
    end

    if @atom.update(attrs)
      attach_optional_contacts(@atom)
      broadcast_atom_event(
        NotificationConstants::NotificationType::ATOM_UPDATED,
        @atom
      )

      render_json_response(
        status_code: 200,
        message: atom_message(MessageService::Atom::ATOM_UPDATED),
        data: { atom: atom_payload(reload_atom_associations(@atom)) }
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

  # GET /v1/atoms/recap
  def read_recap
    recap_args = recap_params
    payload = Atoms::RecapService.build(
      user: current_user,
      period: recap_args[:period],
      start_date: recap_args[:start_date],
      end_date: recap_args[:end_date]
    )

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::RECAP_FETCHED),
      data: { recap: payload }
    )
  end

  # GET /v1/atoms/reminders
  def read_reminders
    status_filter = reminder_filter_params[:status].to_s.strip.downcase.presence || AtomConstants::ReminderStatus::CONFIRMED
    include_all = status_filter == "all"

    atoms_with_reminders = current_user.atoms
                                       .kept
                                       .where("jsonb_array_length(COALESCE(metadata->'reminders', '[]'::jsonb)) > 0")
                                       .select(:id, :title, :category_id, :meeting_started_at, :created_at, :metadata)

    collected = []
    atoms_with_reminders.each do |atom|
      Array(atom.metadata.reminders).each_with_index do |item, idx|
        next unless item.is_a?(Hash)

        item_status = Atom::Metadata.reminder_status_for(item)
        next if item_status == AtomConstants::ReminderStatus::DISMISSED
        next unless include_all || item_status == status_filter

        collected << serialize_user_reminder(atom, item, idx, item_status)
      end
    end

    sorted = sort_user_reminders(collected)
    completed_count = sorted.count { |entry| entry[:completed] }
    active_count = sorted.size - completed_count

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOMS_FETCHED),
      data: {
        reminders: sorted,
        counts: {
          active: active_count,
          completed: completed_count,
          total: sorted.size
        }
      }
    )
  end

  # POST /v1/atoms/prep-brief
  def create_prep_brief
    brief_args = prep_brief_params
    title = brief_args[:title].to_s.strip
    if title.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::TITLE_REQUIRED),
        error: atom_message(MessageService::Atom::TITLE_PARAMETER_MISSING)
      )
      return
    end

    brief = Atoms::PrepBriefService.generate(
      user: current_user,
      title: title,
      contacts: Array(brief_args[:contacts]),
      start_at: brief_args[:start_at],
      locale: request_locale
    )

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::PREP_BRIEF_FETCHED),
      data: { prep_brief: brief }
    )
  end

  # PUT /v1/atoms/:id/reminders/confirm
  def update_confirm_reminders
    args = reminder_confirm_params
    has_selective_lists = args.key?(:confirm_ids) || args.key?(:dismiss_ids)
    confirm_set = Array(args[:confirm_ids]).map(&:to_s)
    dismiss_set = Array(args[:dismiss_ids]).map(&:to_s)

    @atom.reload.with_lock do
      reminders = Array(@atom.metadata.reminders).map { |item| item.is_a?(Hash) ? item.dup : item }
      reminders.each_with_index do |item, idx|
        next unless item.is_a?(Hash)

        item_id = Atom::Metadata.reminder_id_for(item, idx)
        item[AtomConstants::ReminderKey::ID] = item_id

        if has_selective_lists
          if confirm_set.include?(item_id)
            item[AtomConstants::ReminderKey::STATUS] = AtomConstants::ReminderStatus::CONFIRMED
          elsif dismiss_set.include?(item_id)
            item[AtomConstants::ReminderKey::STATUS] = AtomConstants::ReminderStatus::DISMISSED
          end
        elsif Atom::Metadata.reminder_status_for(item) == AtomConstants::ReminderStatus::PROPOSED
          item[AtomConstants::ReminderKey::STATUS] = AtomConstants::ReminderStatus::CONFIRMED
        end
      end

      @atom.metadata.reminders = reminders
      @atom.update!(metadata: @atom.metadata)
    end

    Atoms::SendReminderPushJob.schedule_for(@atom)

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_UPDATED),
      data: { atom: atom_payload(@atom) }
    )
  end

  # PUT /v1/atoms/:id/reminders/:reminder_id
  def update_reminder
    args = reminder_update_params
    fields = %i[completed status title due_at remind_at]
    unless fields.any? { |key| args.key?(key) }
      return render_reminder_error(atom_message(MessageService::Atom::COMPLETED_REQUIRED))
    end

    validated = parse_reminder_updates(args)
    return if performed?

    reminder_id = args[:reminder_id].to_s
    updated_item = nil

    @atom.reload.with_lock do
      reminders = Array(@atom.metadata.reminders).map { |item| item.is_a?(Hash) ? item.dup : item }
      reminders.each_with_index do |item, idx|
        next unless item.is_a?(Hash)

        item_id = Atom::Metadata.reminder_id_for(item, idx)
        next unless item_id == reminder_id

        item[AtomConstants::ReminderKey::ID] = item_id
        apply_reminder_updates!(item, validated)
        updated_item = item
        break
      end

      if updated_item
        @atom.metadata.reminders = reminders
        @atom.update!(metadata: @atom.metadata)
      end
    end

    unless updated_item
      return render_json_response(
        status_code: 404,
        message: atom_message(MessageService::Atom::REMINDER_NOT_FOUND),
        error: atom_message(MessageService::Atom::REMINDER_NOT_FOUND)
      )
    end

    if Atom::Metadata.reminder_status_for(updated_item) == AtomConstants::ReminderStatus::CONFIRMED &&
       updated_item[AtomConstants::ReminderKey::COMPLETED] != true
      Atoms::SendReminderPushJob.schedule_for(@atom)
    end

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_UPDATED),
      data: { atom: atom_payload(@atom) }
    )
  end

  # POST /v1/atoms/:id/follow-up-draft
  def create_follow_up_draft
    draft = Atoms::FollowUpDraftService.generate(
      user: current_user,
      atom: @atom,
      locale: request_locale
    )

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::FOLLOW_UP_DRAFT_READY),
      data: { draft: draft }
    )
  end

  # POST /v1/atoms/:id/share
  def create_share
    @atom.enable_sharing!

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::SHARE_ENABLED),
      data: { atom: atom_payload(@atom) }
    )
  end

  # DELETE /v1/atoms/:id/share
  def destroy_share
    @atom.revoke_sharing!

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::SHARE_REVOKED),
      data: { atom: atom_payload(@atom) }
    )
  end

  # POST /v1/atoms/from-note
  def create_from_note
    permitted = from_note_params
    note = permitted[:note]

    if note.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::NOTE_REQUIRED),
        error: atom_message(MessageService::Atom::NOTE_PARAMETER_MISSING)
      )
      return
    end

    summary_blocks = build_summary_blocks(permitted[:summary])
    reminders = build_note_task_reminders(permitted[:tasks])
    should_enrich = CreditsService.sufficient_credits?(current_user)
    initial_status = (summary_blocks.blank? && should_enrich) ? AtomConstants::Status::PROCESSING : AtomConstants::Status::COMPLETED

    metadata = Atom::Metadata.new(
      locale: LocaleService.normalize(request_locale),
      timezone: Current.timezone.presence
    )
    metadata.reminders = reminders if reminders.any?

    atom = current_user.atoms.create!(
      title: derive_explicit_or_text_title(permitted[:title], note),
      source: AtomConstants::Source::NOTE,
      note: note,
      summary_blocks: summary_blocks,
      status: initial_status,
      category_id: resolved_category_id,
      metadata: metadata
    )

    Atoms::EnrichTextAtomJob.perform_later(atom.id, request_locale) if should_enrich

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
    permitted = from_url_params
    url = permitted[:url]

    if url.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::URL_REQUIRED),
        error: atom_message(MessageService::Atom::URL_PARAMETER_MISSING)
      )
      return
    end

    atom = current_user.atoms.create!(
      title: permitted[:title].presence || atom_message(MessageService::Atom::DEFAULT_URL_TITLE),
      source: AtomConstants::Source::URL,
      status: AtomConstants::Status::DRAFT,
      metadata: Atom::Metadata.new(
        locale: LocaleService.normalize(request_locale),
        url: url
      ),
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

  PROCESSABLE_ASSET_FORMATS = [
    AssetConstants::AssetFormat::AUDIO,
    AssetConstants::AssetFormat::DOC,
    AssetConstants::AssetFormat::IMAGE
  ].freeze

  # POST /v1/atoms/from-asset
  def create_from_asset
    permitted = from_asset_params
    asset = Asset.find_by(id: permitted[:asset_id])
    asset = nil unless asset&.owned_by?(current_user)

    if asset.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::ASSET_REQUIRED),
        error: atom_message(MessageService::Atom::ASSET_NOT_FOUND)
      )
      return
    end

    atom = current_user.atoms.create!(
      title: permitted[:title].presence || asset_title_for(asset),
      source: AtomConstants::Source::ASSET,
      status: AtomConstants::Status::DRAFT,
      duration_secs: asset.duration_secs,
      category_id: resolved_category_id,
      metadata: Atom::Metadata.new(
        locale: LocaleService.normalize(request_locale),
        stt_language: permitted[:language].presence
      )
    )
    asset.update!(assetable: atom)

    # Audio & document processing run asynchronously on the Waka :ai queue with
    # retries and a completion push notification so clients never block.
    if PROCESSABLE_ASSET_FORMATS.include?(asset.format)
      unless CreditsService.sufficient_credits?(current_user)
        atom.metadata.failure_reason = AtomConstants::FailureReason::INSUFFICIENT_CREDITS
        atom.update!(status: AtomConstants::Status::FAILED, metadata: atom.metadata)
        broadcast_atom_event(
          NotificationConstants::NotificationType::ATOM_UPDATED,
          atom
        )
        render_json_response(
          status_code: 422,
          message: atom_message(MessageService::Atom::INSUFFICIENT_CREDITS),
          error: atom_message(MessageService::Atom::INSUFFICIENT_CREDITS),
          data: { insufficient_credits: true, credits: current_user.reload.credits.to_f.round(CreditConstants::Pricing::PRECISION) }
        )
        return
      end

      atom.update!(status: AtomConstants::Status::PROCESSING)
      Atoms::ProcessAssetContentJob.perform_later(atom.id, request_locale)
    else
      atom.update!(status: AtomConstants::Status::COMPLETED)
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
    permitted = from_share_params
    text = permitted[:text]
    url = permitted[:url]

    if text.blank? && url.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::SHARE_REQUIRED),
        error: atom_message(MessageService::Atom::SHARE_PARAMETER_MISSING)
      )
      return
    end

    should_enrich_text = text.present? && url.blank? && CreditsService.sufficient_credits?(current_user)
    atom = current_user.atoms.create!(
      title: derive_explicit_or_text_title(permitted[:title], text) ||
             atom_message(MessageService::Atom::DEFAULT_SHARE_TITLE),
      source: AtomConstants::Source::SHARE,
      note: text.presence,
      status: should_enrich_text ? AtomConstants::Status::PROCESSING : AtomConstants::Status::DRAFT,
      metadata: Atom::Metadata.new(
        locale: LocaleService.normalize(request_locale),
        url: url,
        timezone: Current.timezone.presence
      ),
      category_id: resolved_category_id
    )

    if url.present? && text.blank?
      process_url_content(atom, url)
    elsif text.present? && should_enrich_text
      Atoms::EnrichTextAtomJob.perform_later(atom.id, request_locale)
    elsif text.present?
      atom.update!(status: AtomConstants::Status::COMPLETED)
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
  def read_speaker_suggestions
    suggestions = Ai::SpeakerSuggester.suggest_for(@atom, refresh: params.permit(:refresh)[:refresh] == "true")

    render_json_response(
      status_code: 200,
      message: "OK",
      data: { suggestions: suggestions }
    )
  end

  # POST /v1/atoms/:id/speakers/assign
  # Relabels a transcript speaker and binds them either to the account owner's
  # voice profile or a workspace Contact (creating/updating AtomContact and
  # enrolling their voice sample in the background).
  def update_assign_speaker
    args = update_assign_speaker_params
    old_speaker = args[:old_speaker].to_s.strip
    new_speaker = args[:new_speaker].to_s.strip
    if old_speaker.blank? || new_speaker.blank?
      return render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::UPDATE_FAILED),
        error: atom_message(MessageService::Atom::UPDATE_FAILED)
      )
    end

    apply_to_all = args.key?(:apply_to_all) ? ActiveModel::Type::Boolean.new.cast(args[:apply_to_all]) != false : true
    segment_index = args[:segment_index].present? ? args[:segment_index].to_i : nil
    is_owner = ActiveModel::Type::Boolean.new.cast(args[:is_owner]) == true ||
               (current_user.name.present? && new_speaker.casecmp?(current_user.name.strip))

    updated_segments = relabel_transcript_segments(
      @atom.transcript_segments,
      old_speaker: old_speaker,
      new_speaker: new_speaker,
      apply_to_all: apply_to_all,
      segment_index: segment_index
    )

    @atom.update!(transcript_segments: updated_segments)

    if is_owner
      Atoms::LearnSpeakerVoiceJob.perform_later(
        @atom.id,
        new_speaker,
        SpeechConstants::VoiceTarget::USER,
        current_user.id
      )
    elsif !SpeechService::SpeakerNamer.placeholder?(new_speaker)
      linked_contact = args[:contact_id].present? ? current_user.contacts.kept.find_by(id: args[:contact_id]) : nil
      contact = Contacts::SyncService.upsert_from_speaker!(
        atom: @atom,
        display_name: linked_contact&.resolved_display_name.presence || new_speaker,
        email: args[:email].presence || linked_contact&.email,
        speaker_label: new_speaker,
        source: ContactConstants::Source::MANUAL
      )
      if contact.present?
        Atoms::LearnSpeakerVoiceJob.perform_later(
          @atom.id,
          new_speaker,
          SpeechConstants::VoiceTarget::CONTACT,
          contact.id
        )
      end
    end

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_UPDATED),
      data: { atom: atom_payload(reload_atom_associations(@atom)) }
    )
  end

  # POST /v1/atoms/:id/assets (attach an existing uploaded asset)
  def create_asset
    asset = Asset.find_by(id: params.permit(:asset_id)[:asset_id])
    asset = nil unless asset&.owned_by?(current_user)

    if asset.blank?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::ASSET_REQUIRED),
        error: atom_message(MessageService::Atom::ASSET_NOT_FOUND)
      )
      return
    end

    if asset.format == AssetConstants::AssetFormat::VIDEO
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::VIDEO_ATTACHMENT_UNSUPPORTED),
        error: atom_message(MessageService::Atom::VIDEO_ATTACHMENT_UNSUPPORTED)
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
    maybe_queue_attachment_extraction(asset)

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
    asset = @atom.assets.find(params.permit(:asset_id)[:asset_id])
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
    @atom = current_user.atoms.includes(:assets, :recording, atom_contacts: { contact: :linked_user }).find(params.permit(:id)[:id])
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
      return if @atom.metadata.server_stt_queued

      unless CreditsService.sufficient_credits?(@atom.user)
        Rails.logger.info("[CREDITS] skipping server STT for atom #{@atom.id}: insufficient credits")
        @atom.metadata.failure_reason = AtomConstants::FailureReason::INSUFFICIENT_CREDITS
        @atom.update!(status: AtomConstants::Status::FAILED, metadata: @atom.metadata)
        Atoms::ProcessAssetContentJob.notify_insufficient_credits(@atom)
        return
      end

      @atom.metadata.server_stt_queued = true
      @atom.metadata.timezone ||= Current.timezone if Current.timezone.present?
      @atom.update!(
        status: AtomConstants::Status::PROCESSING,
        recording_status: AtomConstants::RecordingStatus::PROCESSING,
        metadata: @atom.metadata
      )
      Atoms::ProcessAssetContentJob.perform_later(@atom.id, request_locale)
      return
    end

    # Caption-on meetings already carry a transcript; upgrade it with real
    # speaker diarization from the same audio. The live pipeline diarizes
    # slightly behind the audio (its tail can be missing) and short
    # recordings fall back to unlabelled text, so the atom is re-diarized
    # from the complete recording.
    return if @atom.metadata.diarized

    @atom.metadata.diarization_queued = true
    @atom.update!(metadata: @atom.metadata)
    Atoms::DiarizeTranscriptJob.perform_later(@atom.id, request_locale)
  end

  def maybe_queue_attachment_extraction(asset)
    return unless asset.format.to_s.in?(Atoms::ExtractAttachmentJob::EXTRACTABLE_FORMATS)
    return if asset.extracted_text.present?

    Atoms::ExtractAttachmentJob.perform_later(asset.id, @atom.id)
  end

  def atom_payload(atom)
    AtomSerializer.record_attributes(atom, params: { include_assets: true })
  end

  def attach_optional_contacts(atom)
    raw = contacts_params[:contacts]
    return if raw.blank?

    Contacts::SyncService.attach_to_atom!(atom: atom, contacts: raw)
  end

  def reload_atom_associations(atom)
    Atom.includes(:assets, :recording, atom_contacts: { contact: :linked_user }).find(atom.id)
  end

  def contacts_params
    params.permit(contacts: [ :email, :name, :rsvp_status, :is_current_user ])
  end

  def broadcast_atom_event(type, atom)
    SocketService::Client.broadcast(
      user_id: current_user.id,
      message: "",
      data: { type: type, atom_id: atom.id, silent: true }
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

    parsed = Ai::SummaryParser.parse_for_atom(summary, atom)
    note_content = [ content.title, content.description ].compact_blank.join("\n\n")
    atom.metadata.content = source_text.truncate(20_000)
    atom.metadata.timezone ||= Current.timezone if Current.timezone.present?
    atom.metadata.reminders = parsed.reminders if parsed.reminders.any?
    atom.metadata.smart_notes = parsed.smart_notes if parsed.smart_notes.any?

    atom.update!(
      title: parsed.title.presence || content.title.presence || atom.title,
      status: AtomConstants::Status::COMPLETED,
      note: atom.note.presence || note_content.presence,
      summary_blocks: [ { "type" => "summary", "text" => parsed.text } ],
      metadata: atom.metadata
    )
  rescue StandardError => e
    Rails.logger.error("[ATOM-URL] Failed to process URL for atom #{atom.id}: #{e.message}")
  end

  # Runs through Ai::RunService so each summary is recorded in ai_runs
  # (tokens + Ai::CostCalculator cost).
  def summarize_text(atom, text)
    return "" unless CreditsService.sufficient_credits?(atom.user)

    result = Ai::RunService.execute_summarize(
      user: atom.user,
      text: text,
      locale: request_locale,
      metadata: {
        AiConstants::RequestMetadata::ATOM_ID => atom.id,
        AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::URL_IMPORT
      }
    )

    return "" if result[:error].present?

    Ai::Providers::Client.text_from(result)
  rescue StandardError
    ""
  end

  def atom_params
    params.require(:atom).permit(
      :title, :source, :status, :duration_secs, :participants_count, :note, :recording_status, :category_id,
      :meeting_started_at, :meeting_ended_at,
      summary_blocks: [], transcript_segments: [ :speaker, :text, :start, :end ], metadata: {}
    )
  end

  # Category changes must point at one of the CURRENT USER's own categories -
  # a foreign or unknown id clears the field instead of leaking a reference
  # into another user's list. Accepts an explicit null to clear.
  #
  # meeting_started_at / meeting_ended_at accept an ISO-8601 string (parsed to
  # the app timezone) or an explicit null to clear; unparsable values clear
  # rather than 500-ing.
  def sanitized_atom_params
    attrs = atom_params
    if attrs.key?(:category_id)
      attrs[:category_id] = current_user.categories.find_by(id: attrs[:category_id])&.id
    end
    %i[meeting_started_at meeting_ended_at].each do |field|
      next unless attrs.key?(field)

      attrs[field] = parse_optional_time(attrs[field])
    end
    attrs
  end

  def parse_optional_time(value)
    raw = value.to_s
    return nil if raw.blank?

    Time.zone.parse(raw)
  rescue ArgumentError
    nil
  end

  # Resolves the optional category_id param to one of the CURRENT USER's kept
  # categories (invalid or foreign ids simply leave the atom uncategorized
  # instead of 500-ing).
  def resolved_category_id
    raw = params.permit(:category_id)[:category_id].presence
    return nil if raw.blank?

    current_user.categories.find_by(id: raw)&.id
  end

  def from_note_params
    params.permit(:note, :title, :category_id, :summary, tasks: [])
  end

  def derive_explicit_or_text_title(explicit_title, raw_text, max_length: 60)
    clean_explicit = explicit_title.to_s.gsub(/\s+/, " ").strip
    return clean_explicit if clean_explicit.present?

    derive_note_title(raw_text, max_length: max_length)
  end

  def derive_note_title(text, max_length: 60)
    first_line = text.to_s.each_line.map { |line| line.gsub(/\A\s*(?:\#{1,6}\s+|[-*•]\s+)/, "").strip }.find(&:present?)
    clean = first_line.to_s.gsub(/\s+/, " ").strip
    return nil if clean.blank?
    return clean if clean.length <= max_length

    word_cut = clean.truncate(max_length, separator: /\s+/, omission: "").strip
    word_cut.presence || clean.truncate(max_length, omission: "")
  end

  def build_summary_blocks(raw_summary)
    text = raw_summary.to_s.strip
    return [] if text.blank?

    [
      {
        AtomConstants::SummaryBlockKey::TYPE => AtomConstants::SummaryBlockType::SUMMARY,
        AtomConstants::SummaryBlockKey::TEXT => text
      }
    ]
  end

  def build_note_task_reminders(raw_tasks)
    Array(raw_tasks)
      .filter_map { |entry| entry.to_s.strip.presence }
      .uniq
      .first(25)
      .map do |title|
        {
          AtomConstants::ReminderKey::ID => SecureRandom.uuid,
          AtomConstants::ReminderKey::TITLE => title,
          AtomConstants::ReminderKey::KIND => AtomConstants::ReminderKind::TASK,
          AtomConstants::ReminderKey::STATUS => AtomConstants::ReminderStatus::PROPOSED,
          AtomConstants::ReminderKey::COMPLETED => false
        }
      end
  end

  def from_url_params
    params.permit(:url, :title, :category_id)
  end

  def from_asset_params
    params.permit(:asset_id, :title, :language, :category_id)
  end

  def from_share_params
    params.permit(:text, :url, :title, :category_id)
  end

  def atom_message(key, **options)
    MessageService::Atom.t(key, **options)
  end

  def index_params
    params.permit(:status, :source, :category_id, :search, :limit)
  end

  def recap_params
    params.permit(:period, :start_date, :end_date)
  end

  def prep_brief_params
    params.permit(:title, :start_at, contacts: [])
  end

  def reminder_filter_params
    params.permit(:status)
  end

  def serialize_user_reminder(atom, item, idx, item_status)
    {
      id: Atom::Metadata.reminder_id_for(item, idx),
      atom_id: atom.id,
      atom_title: atom.title,
      category_id: atom.category_id,
      title: item[AtomConstants::ReminderKey::TITLE].to_s,
      kind: item[AtomConstants::ReminderKey::KIND].to_s.presence || AtomConstants::ReminderKind::TASK,
      status: item_status,
      due_at: item[AtomConstants::ReminderKey::DUE_AT],
      remind_at: item[AtomConstants::ReminderKey::REMIND_AT],
      completed: item[AtomConstants::ReminderKey::COMPLETED] == true,
      notified_at: item[AtomConstants::ReminderKey::NOTIFIED_AT]
    }
  end

  def sort_user_reminders(items)
    items.sort_by do |entry|
      completed = entry[:completed] ? 1 : 0
      due = parse_sort_time(entry[:due_at])
      if completed.zero?
        [ 0, due ? 0 : 1, due || Float::INFINITY ]
      else
        [ 1, 0, due ? -due : Float::INFINITY ]
      end
    end
  end

  def parse_sort_time(value)
    return nil if value.blank?

    Time.iso8601(value.to_s).to_i
  rescue ArgumentError
    nil
  end

  def reminder_update_params
    params.permit(:reminder_id, :completed, :status, :title, :due_at, :remind_at)
  end

  def reminder_confirm_params
    params.permit(confirm_ids: [], dismiss_ids: [])
  end

  def update_assign_speaker_params
    params.permit(:old_speaker, :new_speaker, :is_owner, :email, :contact_id, :segment_index, :apply_to_all)
  end

  def relabel_transcript_segments(segments, old_speaker:, new_speaker:, apply_to_all:, segment_index:)
    Array(segments).each_with_index.map do |raw, idx|
      if raw.is_a?(Hash)
        seg = raw.dup
        current_label = seg["speaker"].to_s.strip
        should_replace = apply_to_all ? current_label.casecmp?(old_speaker) : (idx == segment_index)
        seg["speaker"] = new_speaker if should_replace
        seg
      elsif raw.is_a?(String)
        {
          "speaker" => (!apply_to_all && idx == segment_index) ? new_speaker : old_speaker,
          "text" => raw
        }
      else
        raw
      end
    end
  end

  def render_reminder_error(message)
    render_json_response(status_code: 422, message: message, error: message)
  end

  def parse_reminder_updates(args)
    updates = {}
    if args.key?(:completed)
      updates[:completed] = ActiveModel::Type::Boolean.new.cast(args[:completed])
    end

    if args.key?(:status)
      status = args[:status].to_s.strip.downcase
      unless AtomConstants::ReminderStatus::ALL.include?(status)
        render_reminder_error(atom_message(MessageService::Atom::UPDATE_FAILED))
        return nil
      end
      updates[:status] = status
    end

    if args.key?(:title)
      clean_title = args[:title].to_s.strip
      if clean_title.blank?
        render_reminder_error(atom_message(MessageService::Atom::TITLE_REQUIRED))
        return nil
      end
      updates[:title] = clean_title.truncate(
        AiConstants::Summary::MAX_REMINDER_TITLE_LENGTH,
        separator: " ",
        omission: "…"
      )
    end

    if args.key?(:due_at)
      updates[:due_at] = parse_utc_timestamp(args[:due_at])
      return nil if performed?
    end

    if args.key?(:remind_at)
      updates[:remind_at] = parse_utc_timestamp(args[:remind_at])
      return nil if performed?
    end

    updates
  end

  def parse_utc_timestamp(value)
    Time.iso8601(value.to_s).utc
  rescue ArgumentError
    render_reminder_error(atom_message(MessageService::Atom::UPDATE_FAILED))
    nil
  end

  def apply_reminder_updates!(item, updates)
    item[AtomConstants::ReminderKey::COMPLETED] = updates[:completed] if updates.key?(:completed)
    item[AtomConstants::ReminderKey::STATUS] = updates[:status] if updates.key?(:status)
    item[AtomConstants::ReminderKey::TITLE] = updates[:title] if updates.key?(:title)

    if updates[:due_at]
      due_utc = updates[:due_at]
      item[AtomConstants::ReminderKey::DUE_AT] = due_utc.iso8601
      item[AtomConstants::ReminderKey::WINDOW] = AtomConstants::ReminderWindow::EXACT
      unless updates[:remind_at]
        lead = reminder_lead_minutes_for(item)
        computed = due_utc - lead.minutes
        computed = due_utc if computed > due_utc
        item[AtomConstants::ReminderKey::REMIND_AT] = computed.iso8601
      end
    end

    item[AtomConstants::ReminderKey::REMIND_AT] = updates[:remind_at].iso8601 if updates[:remind_at]
  end

  def reminder_lead_minutes_for(item)
    if item[AtomConstants::ReminderKey::KIND].to_s == AtomConstants::ReminderKind::MEETING
      pref_lead = current_user.preferences&.alert_lead_minutes
      return pref_lead.to_i if pref_lead.to_i.positive?

      AiConstants::Summary::DEFAULT_MEETING_LEAD_MINUTES
    else
      AiConstants::Summary::DEFAULT_TASK_LEAD_MINUTES
    end
  end
end
