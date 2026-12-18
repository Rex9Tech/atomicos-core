# app/controllers/v1/ai_controller.rb
class V1::AiController < V1::ApplicationController
  before_action :set_room, only: [ :create_chat, :read_history, :destroy_clear, :update_rename ]

  # GET /v1/ai/presets
  def read_presets
    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOMS_FETCHED),
      data: {
        presets: Ai::ProfileService.slash_presets(locale: request_locale)
      }
    )
  end

  # POST /ai/chat
  def create_chat
    permitted = chat_params
    message = permitted[:message]

    if message.blank?
      render_json_response(
        status_code: 422,
        message: ai_message(MessageService::Ai::MESSAGE_REQUIRED),
        error: ai_message(MessageService::Ai::MESSAGE_PARAMETER_MISSING)
      )
      return
    end

    # Verify positive balance before queueing; exact token-based charge is
    # recorded in Ai::RunService upon completion.
    return unless ensure_sufficient_credits!

    slash_match = permitted[:profile_key].blank? ? Ai::ProfileService.resolve_slash_command(message) : nil
    resolved_profile_key = permitted[:profile_key].presence ||
                           slash_match&.dig(:profile_key) ||
                           Ai::VoiceCommandRouter.resolve_profile_key(message)
    resolved_system_prompt = (current_user.admin? && slash_match.nil?) ? permitted[:system_prompt] : nil

    result = Chat::MessageService.queue_ai_response!(
      user: current_user,
      room: @room,
      content: message,
      profile_key: resolved_profile_key,
      system_prompt: resolved_system_prompt,
      context: permitted[:context],
      atom_id: permitted[:atom_id],
      atom_title: permitted[:atom_title],
      locale: request_locale,
      calendar_snapshot: permitted[:calendar_snapshot]
    )

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::RESPONSE_QUEUED),
      data: {
        message: Chat::MessageSerializer.record_attributes(result.message),
        room_id: @room.id,
        status: "queued",
        job_id: result.job&.job_id,
        operation_id: result.operation_id
      }
    )

  rescue Chat::MessageService::Error => error
    render_json_response(
      status_code: 422,
      message: error.message,
      error: error.message,
      data: { processing: true, room_id: @room.id }
    )
  rescue SolidQueue::Job::EnqueueError, ActiveJob::EnqueueError => error
    Rails.error.report(error)
    render_json_response(
      status_code: 503,
      message: ai_message(MessageService::Ai::QUEUE_FAILED),
      error: ai_message(MessageService::Ai::QUEUE_FAILED)
    )
  end

  # POST /v1/ai/voice-command
  def create_voice_command
    transcript = voice_command_params[:transcript].to_s.strip
    if transcript.blank?
      render_json_response(
        status_code: 422,
        message: ai_message(MessageService::Ai::MESSAGE_REQUIRED),
        error: ai_message(MessageService::Ai::MESSAGE_PARAMETER_MISSING)
      )
      return
    end

    command = Ai::VoiceCommandRouter.route(user: current_user, transcript: transcript)
    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::RESPONSE_QUEUED),
      data: { command: command }
    )
  end

  # GET /ai/history?page=1&limit=50
  def read_history
    messages = @room.messages.chronological.includes(:assets)
    pagy, records = pagy(:offset, messages, limit: pagination_params[:limit])

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::CONVERSATION_HISTORY),
      **Chat::MessageSerializer.collection_pagy(records, pagy)
    )
  end

  # DELETE /ai/clear
  def destroy_clear
    return render_room_busy if @room.processing?

    @room.messages.destroy_all

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::CONVERSATION_CLEARED)
    )
  end

  # PUT /ai/rename
  def update_rename
    title = rename_params[:title]

    if title.blank?
      render_json_response(
        status_code: 422,
        message: ai_message(MessageService::Ai::TITLE_REQUIRED),
        error: ai_message(MessageService::Ai::TITLE_PARAMETER_MISSING)
      )
      return
    end

    @room.update(title: title)

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOM_RENAMED),
      data: {
        room: Chat::RoomSerializer.record_attributes(@room)
      }
    )
  end

  # GET /ai/rooms?page=1&limit=25&search=&scope=general&category_id=
  def read_rooms
    rooms = Chat::RoomService.list(current_user, room_filter_params)
    limit = Chat::RoomService.bounded_limit(pagination_params[:limit])
    pagy, records = pagy(:offset, rooms, limit: limit)
    preload = Chat::RoomService.preload_summary_stats(records)

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOMS_FETCHED),
      **Chat::RoomSerializer.collection_pagy(records, pagy, params: preload)
    )
  end

  # POST /ai/rooms
  #
  # Resolves a conversation thread via Chat::RoomResolver:
  # - `create_new: true` starts a fresh thread (multiple threads allowed per Space)
  # - `topic_key` reuses an existing topic thread or infers its Space
  # - `category_id` resumes the Space's most recent thread or creates one
  def create_room
    permitted = room_create_params
    room = Chat::RoomResolver.resolve!(
      user: current_user,
      category_id: permitted[:category_id],
      atom_id: permitted[:atom_id],
      contact_name: permitted[:contact_name],
      topic_key: permitted[:topic_key],
      title: permitted[:title],
      create_new: permitted[:create_new]
    )

    render_json_response(
      status_code: 201,
      message: ai_message(MessageService::Ai::ROOM_CREATED),
      data: {
        room: Chat::RoomSerializer.record_attributes(room)
      }
    )
  end

  # DELETE /ai/rooms/:id
  def destroy_room
    room = current_user.rooms.find(room_id_param)
    return render_room_busy if room.processing?

    room.destroy

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOM_DELETED)
    )
  end

  # POST /ai/summarize
  def create_summarize
    text = resolve_ai_text

    if text.blank?
      render_json_response(
        status_code: 422,
        message: ai_message(MessageService::Ai::TEXT_REQUIRED),
        error: ai_message(MessageService::Ai::TEXT_PARAMETER_MISSING)
      )
      return
    end
    return unless ensure_sufficient_credits!

    language = LocaleService.language_name(request_locale)
    messages = [
      { role: AiConstants::ChatRole::SYSTEM, content: format(AiConstants::AiPrompt::SUMMARIZE, language: language) },
      { role: AiConstants::ChatRole::USER, content: text }
    ]

    result = run_metered_ai_chat(
      feature: AiConstants::RunFeature::SUMMARIZE,
      messages: messages,
      flow: AiConstants::RunFlow::AI_SUMMARIZE
    )

    if result[:error]
      render_json_response(
        status_code: 500,
        message: ai_message(MessageService::Ai::SERVICE_ERROR),
        error: result[:error]
      )
    else
      response_text = Ai::Providers::Client.text_from(result).presence ||
                      ai_message(MessageService::Ai::NO_RESPONSE)

      persisted = persist_action_to_room(
        command_label: "Summary",
        content: response_text
      )

      render_json_response(
        status_code: 200,
        message: ai_message(MessageService::Ai::SUMMARY_GENERATED),
        data: {
          summary: response_text,
          markdown: response_text,
          **persisted
        }
      )
    end
  end

  # POST /ai/translate
  def create_translate
    permitted = translate_params
    text = permitted[:text]

    if text.blank?
      render_json_response(
        status_code: 422,
        message: ai_message(MessageService::Ai::TEXT_REQUIRED),
        error: ai_message(MessageService::Ai::TEXT_PARAMETER_MISSING)
      )
      return
    end
    return unless ensure_sufficient_credits!

    messages = [
      { role: AiConstants::ChatRole::SYSTEM, content: AiConstants::AiPrompt::TRANSLATE % { language: permitted[:language] } },
      { role: AiConstants::ChatRole::USER, content: text }
    ]

    result = run_metered_ai_chat(
      feature: AiConstants::RunFeature::TRANSLATE,
      messages: messages,
      flow: AiConstants::RunFlow::AI_TRANSLATE
    )

    if result[:error]
      render_json_response(
        status_code: 500,
        message: ai_message(MessageService::Ai::SERVICE_ERROR),
        error: result[:error]
      )
    else
      response_text = Ai::Providers::Client.text_from(result).presence ||
                      ai_message(MessageService::Ai::NO_RESPONSE)

      render_json_response(
        status_code: 200,
        message: ai_message(MessageService::Ai::TRANSLATION_GENERATED),
        data: { translation: response_text }
      )
    end
  end

  # POST /ai/analyze
  def create_analyze
    permitted = analyze_params
    text = permitted[:text]
    analysis_type = permitted[:type].presence || AiConstants::AiPrompt::DEFAULT_ANALYSIS

    if text.blank?
      render_json_response(
        status_code: 422,
        message: ai_message(MessageService::Ai::TEXT_REQUIRED),
        error: ai_message(MessageService::Ai::TEXT_PARAMETER_MISSING)
      )
      return
    end
    return unless ensure_sufficient_credits!

    language = LocaleService.language_name(request_locale)
    toon_fence = AiConstants::AiPrompt::TOON_FENCE
    system_prompt = case analysis_type
    when "sentiment"
      "Analyze the sentiment of the following text. Return ONLY a TOON block (never JSON):\n#{toon_fence}toon\nsentiment: positive\nconfidence: 85\nkey_emotions[2]: optimistic,focused\n#{toon_fence}"
    when "entities"
      "Extract named entities from the following text in their original language/script. Return ONLY a TOON block (never JSON):\n#{toon_fence}toon\npeople[1]: Alice\nplaces[1]: Singapore\norganizations[1]: Acme\ndates[1]: 2026-12-08\n#{toon_fence}"
    when "keywords"
      "Extract key topics and keywords from the following text (keep technical/brand terms verbatim). Return ONLY a TOON block (never JSON):\n#{toon_fence}toon\ntopics[2]: launch,pricing\nkeywords[2]: Q2,roadmap\n#{toon_fence}"
    else
      "Analyze the following text in #{language} and provide concise, evidence-backed insights:"
    end

    messages = [
      { role: AiConstants::ChatRole::SYSTEM, content: system_prompt },
      { role: AiConstants::ChatRole::USER, content: text }
    ]

    result = run_metered_ai_chat(
      feature: AiConstants::RunFeature::ANALYZE,
      messages: messages,
      flow: AiConstants::RunFlow::AI_ANALYZE
    )

    if result[:error]
      render_json_response(
        status_code: 500,
        message: ai_message(MessageService::Ai::SERVICE_ERROR),
        error: result[:error]
      )
    else
      response_text = Ai::Providers::Client.text_from(result).presence ||
                      ai_message(MessageService::Ai::NO_RESPONSE)
      structured = decode_toon_analysis(response_text)

      render_json_response(
        status_code: 200,
        message: ai_message(MessageService::Ai::ANALYSIS_GENERATED),
        data: { analysis: response_text, structured: structured }.compact
      )
    end
  end

  # POST /ai/decisions
  def create_decisions
    text = resolve_ai_text
    return render_ai_text_required if text.blank?
    return unless ensure_sufficient_credits!

    language = LocaleService.language_name(request_locale)
    result = run_structured_prompt(
      format(AiConstants::AiPrompt::DECISIONS, language: language),
      text,
      flow: AiConstants::RunFlow::AI_DECISIONS,
      profile_key: AiConstants::SlashPresetKey::DECISIONS
    )
    if result[:error]
      render_json_response(
        status_code: 500,
        message: ai_message(MessageService::Ai::SERVICE_ERROR),
        error: result[:error]
      )
    else
      decisions = result[:data]["decisions"] || []
      markdown = format_decisions_markdown(decisions)
      persisted = persist_action_to_room(
        command_label: "Decisions",
        content: markdown
      )

      render_json_response(
        status_code: 200,
        message: ai_message(MessageService::Ai::DECISIONS_GENERATED),
        data: {
          decisions: decisions,
          markdown: markdown,
          **persisted
        }
      )
    end
  end

  # POST /ai/tasks
  def create_tasks
    text = resolve_ai_text
    return render_ai_text_required if text.blank?
    return unless ensure_sufficient_credits!

    language = LocaleService.language_name(request_locale)
    result = run_structured_prompt(
      format(AiConstants::AiPrompt::TASKS, language: language),
      text,
      flow: AiConstants::RunFlow::AI_TASKS,
      profile_key: AiConstants::SlashPresetKey::ACTION_PLAN
    )
    if result[:error]
      render_json_response(
        status_code: 500,
        message: ai_message(MessageService::Ai::SERVICE_ERROR),
        error: result[:error]
      )
    else
      tasks = extract_tasks_from_output(result[:data], result[:raw_output])
      markdown = format_tasks_markdown(tasks)
      persisted = persist_action_to_room(
        command_label: "Generate tasks",
        content: markdown
      )

      render_json_response(
        status_code: 200,
        message: ai_message(MessageService::Ai::TASKS_GENERATED),
        data: {
          tasks: tasks,
          markdown: markdown,
          **persisted
        }
      )
    end
  end

  # POST /ai/report
  def create_report
    text = resolve_ai_text
    return render_ai_text_required if text.blank?
    return unless ensure_sufficient_credits!

    language = LocaleService.language_name(request_locale)
    result = run_structured_prompt(
      format(AiConstants::AiPrompt::REPORT, language: language),
      text,
      flow: AiConstants::RunFlow::AI_REPORT,
      profile_key: AiConstants::SlashPresetKey::EXEC_BRIEF
    )
    if result[:error]
      render_json_response(
        status_code: 500,
        message: ai_message(MessageService::Ai::SERVICE_ERROR),
        error: result[:error]
      )
    else
      report = result[:data] || {}
      markdown = format_report_markdown(report)
      persisted = persist_action_to_room(
        command_label: "Report",
        content: markdown
      )

      render_json_response(
        status_code: 200,
        message: ai_message(MessageService::Ai::REPORT_GENERATED),
        data: {
          report: report,
          markdown: markdown,
          **persisted
        }
      )
    end
  end

  private

  def permission_resource_name
    IamConstants::Resource::CHAT_MESSAGES
  end

  def ai_message(key, **options)
    MessageService::Ai.t(key, **options)
  end

  # Resolve the input text for AI command endpoints:
  # 1. Whole specific Space (category) context when a non-General `category_id`
  #    is passed OR the active `room_id` belongs to a specific Space.
  # 2. Single Atom context when `atom_id` is passed (+ optional `text`).
  # 3. Plain `params[:text]` fallback, or full workspace context when General
  #    Space is explicitly selected without explicit text.
  def resolve_ai_text
    permitted = ai_context_params
    explicit_text = permitted[:text].to_s.strip

    category = resolve_ai_category
    if category.present? && !category.general?
      neuron_context = build_category_context(category)
      parts = [ neuron_context ]
      parts << "Current conversation focus:\n#{explicit_text}" if explicit_text.present?
      return parts.compact.reject(&:blank?).join("\n\n").presence
    end

    atom_id = permitted[:atom_id]
    if atom_id.present?
      atom = current_user.atoms.includes(:assets).find_by(id: atom_id)
      if atom.present?
        atom_context = build_atom_context(atom)
        parts = [ atom_context ]
        parts << "Current conversation focus:\n#{explicit_text}" if explicit_text.present?
        return parts.compact.reject(&:blank?).join("\n\n").presence
      end
    end

    return explicit_text if explicit_text.present?

    if category&.general?
      return build_workspace_context
    end

    nil
  end

  def resolve_ai_category
    permitted = ai_context_params
    if permitted[:category_id].present?
      cat = current_user.categories.find_by(id: permitted[:category_id])
      return cat if cat.present?
    end

    if permitted[:room_id].present?
      room = current_user.rooms.includes(:category).find_by(id: permitted[:room_id])
      return room.category if room&.category.present?
    end

    nil
  end

  def build_workspace_context
    atoms = current_user.atoms.kept.includes(:assets).order(created_at: :desc).limit(30)
    return nil if atoms.empty?

    sections = [ "Workspace: All Spaces (#{atoms.size} notes)" ]
    char_budget = 24_000
    used = sections.first.length

    atoms.each_with_index do |atom, idx|
      chunk = "## Note #{idx + 1}: #{atom.title}\n#{build_atom_context(atom)}"
      next if chunk.blank?
      break if used + chunk.length > char_budget && sections.size > 1

      sections << chunk
      used += chunk.length
    end

    sections.join("\n\n")
  end

  def build_category_context(category)
    atoms = category.atoms.kept.includes(:assets).order(created_at: :desc).limit(30)
    return nil if atoms.empty?

    sections = [ "Space: #{category.name} (#{atoms.size} atoms)" ]
    char_budget = 24_000
    used = sections.first.length

    atoms.each_with_index do |atom, idx|
      chunk = "## Atom #{idx + 1}: #{atom.title}\n#{build_atom_context(atom)}"
      next if chunk.blank?
      break if used + chunk.length > char_budget && sections.size > 1

      sections << chunk
      used += chunk.length
    end

    sections.join("\n\n")
  end

  def build_atom_context(atom)
    parts = [ atom.note ]
    Array(atom.summary_blocks).each do |b|
      parts << (b.is_a?(Hash) ? (b["text"] || b["content"] || b["title"]) : b)
    end
    Array(atom.transcript_segments).each do |s|
      parts << (s.is_a?(Hash) ? (s["text"] || s["content"]) : s)
    end
    Array(atom.assets).each do |asset|
      extracted = asset.try(:extracted_text)
      parts << extracted if extracted.present?
    end
    parts.compact.map(&:to_s).reject(&:blank?).join("\n\n")
  end

  def ensure_sufficient_credits!
    return true if CreditsService.sufficient_credits?(current_user)

    render_json_response(
      status_code: 422,
      message: ai_message(MessageService::Ai::INSUFFICIENT_CREDITS),
      error: ai_message(MessageService::Ai::INSUFFICIENT_CREDITS),
      data: { insufficient_credits: true, credits: current_user.reload.credits.to_f.round(CreditConstants::Pricing::PRECISION) }
    )
    false
  end

  def run_metered_ai_chat(feature:, messages:, flow:, profile_key: nil)
    system_message = messages.find { |msg| msg[:role] == AiConstants::ChatRole::SYSTEM }
    user_message = messages.find { |msg| msg[:role] == AiConstants::ChatRole::USER }
    Ai::RunService.execute_prompt(
      user: current_user,
      feature: feature,
      profile_key: profile_key.presence || feature,
      system_prompt: system_message&.dig(:content).to_s,
      user_content: user_message&.dig(:content).to_s,
      metadata: { flow: flow }
    )
  end

  def run_structured_prompt(prompt, text, flow: AiConstants::RunFlow::AI_STRUCTURED, profile_key: nil)
    messages = [
      { role: AiConstants::ChatRole::SYSTEM, content: prompt },
      { role: AiConstants::ChatRole::USER, content: text }
    ]
    result = run_metered_ai_chat(
      feature: AiConstants::RunFeature::ANALYZE,
      messages: messages,
      flow: flow,
      profile_key: profile_key
    )
    return { error: result[:error] } if result[:error]

    response_text = Ai::Providers::Client.text_from(result)
    { data: parse_ai_toon_response(response_text), raw_output: response_text }
  end

  def extract_tasks_from_output(parsed_data, raw_output)
    structured = Array(parsed_data.is_a?(Hash) ? parsed_data["tasks"] : nil).filter_map do |entry|
      title = entry.is_a?(Hash) ? entry["title"].to_s.strip : entry.to_s.strip
      next if title.blank?

      { "title" => title }
    end
    return structured.first(25) if structured.any?

    # Fallback when the model responds with Markdown bullets or numbered steps.
    raw_output.to_s.lines.filter_map do |line|
      stripped = line.strip
      next unless stripped.match?(/\A(?:[-*•]|\d+[.)])\s+/)

      cleaned = stripped
                .sub(/\A(?:[-*•]|\d+[.)])\s+/, "")
                .sub(/\A\[[ xX]\]\s+/, "")
                .gsub(/\A\*\*|\*\*\z/, "")
                .strip
      next if cleaned.blank? || cleaned.start_with?("#")

      { "title" => cleaned }
    end.first(25)
  end

  def parse_ai_toon_response(text)
    converted = Ai::ToonService.toon_to_json(text.to_s.strip).to_s.strip
    unwrapped = converted.sub(/\A```(?:json)?\s*/i, "").sub(/\s*```\z/, "")
    start = unwrapped.index("{")
    finish = unwrapped.rindex("}")
    return {} if start.nil? || finish.nil?

    JSON.parse(unwrapped[start..finish])
  rescue JSON::ParserError
    {}
  end

  def render_ai_text_required
    render_json_response(
      status_code: 422,
      message: ai_message(MessageService::Ai::TEXT_REQUIRED),
      error: ai_message(MessageService::Ai::TEXT_PARAMETER_MISSING)
    )
  end

  def set_room
    room_id = ai_context_params[:room_id]

    if room_id.present?
      @room = current_user.rooms.find(room_id)
    elsif action_name == "create_chat" && smart_room_context_present?
      permitted = chat_params
      @room = Chat::RoomResolver.resolve!(
        user: current_user,
        category_id: permitted[:category_id],
        atom_id: permitted[:atom_id],
        contact_name: permitted[:contact_name],
        topic_key: permitted[:topic_key],
        title: permitted[:room_title].presence || permitted[:atom_title].presence
      )
    else
      @room = Chat::RoomService.default_general_room!(current_user)
    end
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: ai_message(MessageService::Ai::NOT_FOUND),
      error: ai_message(MessageService::Ai::NOT_FOUND)
    )
  end

  def smart_room_context_present?
    permitted = chat_params
    permitted[:topic_key].present? ||
      permitted[:atom_id].present? ||
      permitted[:contact_name].present? ||
      permitted[:category_id].present?
  end

  def render_room_busy
    render_json_response(
      status_code: 422,
      message: ai_message(MessageService::Ai::ROOM_BUSY),
      error: ai_message(MessageService::Ai::ROOM_BUSY)
    )
  end

  # Persists a structured/command AI action as a real user + assistant turn
  # inside the active chat room so it appears in chat history on reopen.
  def persist_action_to_room(command_label:, content:)
    permitted = ai_context_params
    return {} if permitted[:room_id].blank? || content.to_s.strip.blank?

    room = current_user.rooms.find_by(id: permitted[:room_id])
    return {} if room.blank?

    label = permitted[:action_label].to_s.strip.presence || command_label
    user_msg = room.messages.create!(
      role: AiConstants::ChatRole::USER,
      content: label,
      metadata: { "status" => AiConstants::ChatStatus::COMPLETED }
    )
    assistant_msg = room.messages.create!(
      role: AiConstants::ChatRole::ASSISTANT,
      content: content.to_s.strip,
      metadata: { "status" => AiConstants::ChatStatus::COMPLETED }
    )
    room.touch
    {
      user_message_id: user_msg.id,
      assistant_message_id: assistant_msg.id
    }
  rescue StandardError => e
    Rails.logger.warn("[AI-ACTION] failed to persist action to room #{ai_context_params[:room_id]}: #{e.message}")
    {}
  end

  def decode_toon_analysis(raw_output)
    inner = raw_output.to_s.match(/```toon\s*\n(.*?)\n```/mi)&.captures&.first || raw_output.to_s
    Ai::ToonService.decode(inner)
  rescue StandardError
    nil
  end

  def chat_params
    params.permit(
      :message, :system_prompt, :context, :atom_id, :atom_title,
      :profile_key, :category_id, :topic_key, :contact_name, :room_title,
      AiConstants::Calendar::PERMITTED_SNAPSHOT_PARAM
    )
  end

  def voice_command_params
    params.permit(:transcript)
  end

  def pagination_params
    params.permit(:limit)
  end

  def room_filter_params
    params.permit(:category_id, :scope, :search)
  end

  def rename_params
    params.permit(:title)
  end

  def room_create_params
    params.permit(:category_id, :title, :create_new, :topic_key, :atom_id, :contact_name)
  end

  def room_id_param
    params.permit(:id)[:id]
  end

  def translate_params
    params.permit(:text, :language)
  end

  def analyze_params
    params.permit(:text, :type)
  end

  def ai_context_params
    params.permit(:text, :atom_id, :category_id, :room_id, :action_label)
  end

  def format_decisions_markdown(decisions)
    items = Array(decisions).filter_map do |d|
      next unless d.is_a?(Hash)
      title = d["title"].to_s.strip
      detail = d["detail"].to_s.strip
      next if title.blank? && detail.blank?
      detail.present? ? "- **#{title}**: #{detail}" : "- **#{title}**"
    end
    items.empty? ? "No decisions identified." : "### Decisions\n\n#{items.join("\n")}"
  end

  def format_tasks_markdown(tasks)
    items = Array(tasks).filter_map do |t|
      next unless t.is_a?(Hash)
      title = t["title"].to_s.strip
      next if title.blank?
      "- [ ] #{title}"
    end
    items.empty? ? "No tasks identified." : "### Tasks\n\n#{items.join("\n")}"
  end

  def format_report_markdown(report)
    return "No report generated." unless report.is_a?(Hash)

    sections = []
    summary = report["summary"].to_s.strip
    sections << summary if summary.present?

    {
      "Key Points" => report["key_points"],
      "Action Items" => report["action_items"],
      "Risks" => report["risks"]
    }.each do |heading, list|
      entries = Array(list).map(&:to_s).map(&:strip).reject(&:blank?)
      next if entries.empty?
      sections << "### #{heading}\n#{entries.map { |e| "- #{e}" }.join("\n")}"
    end

    sections.empty? ? "No report generated." : sections.join("\n\n")
  end
end
