# app/controllers/v1/ai_controller.rb
class V1::AiController < V1::ApplicationController
  before_action :set_room, only: [ :create_chat, :read_history, :destroy_clear, :update_rename ]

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

    result = Chat::MessageService.queue_ai_response!(
      user: current_user,
      room: @room,
      content: message,
      system_prompt: current_user.admin? ? permitted[:system_prompt] : nil,
      context: permitted[:context],
      atom_id: permitted[:atom_id],
      atom_title: permitted[:atom_title]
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

  # GET /ai/rooms?page=1&limit=10
  def read_rooms
    rooms = current_user.rooms.recent.includes(:messages)
    pagy, records = pagy(:offset, rooms, limit: pagination_params[:limit])

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOMS_FETCHED),
      **Chat::RoomSerializer.collection_pagy(records, pagy)
    )
  end

  # POST /ai/rooms
  #
  # With a category_id the call is get-or-create: a molecule keeps ONE home
  # room, so asking about it again reopens the same history. Without one it
  # always creates a fresh room.
  def create_room
    permitted = room_create_params
    category = current_user.categories.find_by(id: permitted[:category_id]) if permitted[:category_id].present?

    room =
      if category
        Chat::Room.for_category(
          user: current_user,
          category: category,
          title: permitted[:title].presence
        )
      else
        current_user.rooms.create!(
          title: permitted[:title].presence || ai_message(MessageService::Ai::DEFAULT_ROOM_TITLE)
        )
      end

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

    messages = [
      { role: AiConstants::ChatRole::SYSTEM, content: AiConstants::AiPrompt::SUMMARIZE },
      { role: AiConstants::ChatRole::USER, content: text }
    ]

    result = run_metered_ai_chat(
      feature: AiConstants::RunFeature::SUMMARIZE,
      messages: messages,
      temperature: 0.5,
      max_tokens: 3_000,
      flow: "ai_summarize"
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
      temperature: 0.3,
      max_tokens: 3_000,
      flow: "ai_translate"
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

    toon_fence = AiConstants::AiPrompt::TOON_FENCE
    system_prompt = case analysis_type
    when "sentiment"
      "Analyze the sentiment of the following text. Return ONLY a TOON block (never JSON):\n#{toon_fence}toon\nsentiment: positive\nconfidence: 85\nkey_emotions[2]: optimistic,focused\n#{toon_fence}"
    when "entities"
      "Extract named entities from the following text. Return ONLY a TOON block (never JSON):\n#{toon_fence}toon\npeople[1]: Alice\nplaces[1]: Singapore\norganizations[1]: Acme\ndates[1]: 2026-12-08\n#{toon_fence}"
    when "keywords"
      "Extract key topics and keywords from the following text. Return ONLY a TOON block (never JSON):\n#{toon_fence}toon\ntopics[2]: launch,pricing\nkeywords[2]: Q2,roadmap\n#{toon_fence}"
    else
      "Analyze the following text and provide concise insights:"
    end

    messages = [
      { role: AiConstants::ChatRole::SYSTEM, content: system_prompt },
      { role: AiConstants::ChatRole::USER, content: text }
    ]

    result = run_metered_ai_chat(
      feature: AiConstants::RunFeature::ANALYZE,
      messages: messages,
      temperature: 0.3,
      max_tokens: 3_000,
      flow: "ai_analyze"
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

    result = run_structured_prompt(AiConstants::AiPrompt::DECISIONS, text, flow: "ai_decisions")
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

    result = run_structured_prompt(AiConstants::AiPrompt::TASKS, text, flow: "ai_tasks")
    if result[:error]
      render_json_response(
        status_code: 500,
        message: ai_message(MessageService::Ai::SERVICE_ERROR),
        error: result[:error]
      )
    else
      tasks = result[:data]["tasks"] || []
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

    result = run_structured_prompt(AiConstants::AiPrompt::REPORT, text, flow: "ai_report")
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
  # 1. Whole Neuron (category) context when `category_id` is passed OR the
  #    active `room_id` belongs to a Neuron - includes all kept atoms inside
  #    that Neuron plus any explicit conversation `text`.
  # 2. Single Atom context when `atom_id` is passed (+ optional `text`).
  # 3. Plain `params[:text]` fallback.
  def resolve_ai_text
    permitted = ai_context_params
    explicit_text = permitted[:text].to_s.strip

    category = resolve_ai_category
    if category.present?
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

    explicit_text.presence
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

  def build_category_context(category)
    atoms = category.atoms.kept.includes(:assets).order(created_at: :desc).limit(30)
    return nil if atoms.empty?

    sections = [ "Neuron: #{category.name} (#{atoms.size} atoms)" ]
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

  def run_metered_ai_chat(feature:, messages:, temperature:, max_tokens:, flow:)
    provider = AiConstants::Provider.default_provider
    model = AiConstants::Provider.config_for(provider)&.dig(:model).to_s
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = Ai::Providers::Client.chat(
      provider: provider,
      messages: messages,
      temperature: temperature,
      max_tokens: max_tokens
    )
    latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
    record_utility_run_and_charge(
      feature: feature,
      provider: provider,
      model: model,
      messages: messages,
      result: result,
      latency_ms: latency_ms,
      flow: flow
    )
    result
  end

  def record_utility_run_and_charge(feature:, provider:, model:, messages:, result:, latency_ms:, flow:)
    usage = result[AiConstants::UsageKeys::USAGE] || {}
    prompt_tokens = usage[AiConstants::UsageKeys::PROMPT_TOKENS].to_i
    completion_tokens = usage[AiConstants::UsageKeys::COMPLETION_TOKENS].to_i
    output = result[:error].present? ? "" : Ai::Providers::Client.text_from(result).to_s
    cost = if prompt_tokens.positive? || completion_tokens.positive?
      Ai::CostCalculator.calculate(
        provider: provider,
        model: model,
        prompt_tokens: prompt_tokens,
        completion_tokens: completion_tokens
      )
    else
      0.0
    end

    profile = Ai::ProfileService.resolve!(feature)
    run = Ai::Run.create!(
      user: current_user,
      profile: profile,
      feature: feature,
      provider: provider,
      model: model,
      status: result[:error].present? ? AiConstants::RunStatus::FAILED : AiConstants::RunStatus::COMPLETED,
      input_messages_count: messages.size,
      input_chars: messages.sum { |msg| msg[:content].to_s.length },
      output_chars: output.length,
      prompt_tokens: prompt_tokens,
      completion_tokens: completion_tokens,
      total_tokens: usage[AiConstants::UsageKeys::TOTAL_TOKENS] || (prompt_tokens + completion_tokens),
      cost: cost,
      latency_ms: latency_ms,
      error: result[:error],
      metadata: { flow: flow }
    )

    return if result[:error].present?

    meta = { "ai_run_id" => run.id, "flow" => flow }
    if feature.to_s == AiConstants::RunFeature::SUMMARIZE.to_s
      CreditsService.charge_summary(
        user: current_user,
        prompt_tokens: prompt_tokens,
        completion_tokens: completion_tokens,
        cost_usd: cost,
        metadata: meta
      )
    else
      CreditsService.charge_chat(
        user: current_user,
        prompt_tokens: prompt_tokens,
        completion_tokens: completion_tokens,
        cost_usd: cost,
        metadata: meta
      )
    end
  rescue StandardError => e
    Rails.logger.warn("[AI-UTILITY] metering skipped (#{flow}): #{e.message}")
  end

  def run_structured_prompt(prompt, text, flow: "ai_structured")
    messages = [
      { role: AiConstants::ChatRole::SYSTEM, content: prompt },
      { role: AiConstants::ChatRole::USER, content: text }
    ]
    result = run_metered_ai_chat(
      feature: AiConstants::RunFeature::ANALYZE,
      messages: messages,
      temperature: 0.3,
      max_tokens: 3_000,
      flow: flow
    )
    return { error: result[:error] } if result[:error]

    response_text = Ai::Providers::Client.text_from(result)
    { data: parse_ai_toon_response(response_text) }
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
    else
      @room = current_user.rooms.first_or_create(
        title: ai_message(MessageService::Ai::DEFAULT_ROOM_TITLE)
      )
    end
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: ai_message(MessageService::Ai::NOT_FOUND),
      error: ai_message(MessageService::Ai::NOT_FOUND)
    )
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
    params.permit(:message, :system_prompt, :context, :atom_id, :atom_title)
  end

  def pagination_params
    params.permit(:limit)
  end

  def rename_params
    params.permit(:title)
  end

  def room_create_params
    params.permit(:category_id, :title)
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
