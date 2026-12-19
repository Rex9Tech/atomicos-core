# frozen_string_literal: true

# app/constants/ai_constants.rb
module AiConstants
  module AiPrompt
    TOON_FENCE = "\x60\x60\x60"
    MMI_OUTPUT_GUIDANCE = <<~GUIDANCE.strip.freeze
      Mixed-Multilingual Intelligence (MMI): source transcripts, notes, or attached files may be in English, Burmese, Chinese, or rapid mixed code-switching. Write ALL explanations, headings, bullets, and analysis in natural, idiomatic %{language} (use modern Myanmar Unicode script when writing Burmese, never stiff literal translation and never romanized Burmese). Keep important foreign or adopted technical terms, product/brand names, acronyms, proper nouns, metrics, and quoted key phrases verbatim in their original script, adding brief context in %{language} only where helpful. Never use Unicode em-dashes; use regular hyphens (-) or commas instead.
    GUIDANCE
    SUMMARIZE = <<~PROMPT
      Summarize the following content concisely in %{language}. Lead with the main outcome or takeaway, then state key facts, decisions, owners, and numbers.
      #{MMI_OUTPUT_GUIDANCE}
    PROMPT
    SUMMARIZE_MARKDOWN = <<~PROMPT
      Summarize the following content into a concise, scannable markdown brief. Lead with a short bold heading and sharp bullet points covering key outcomes, concrete decisions, owners, metrics/numbers, dates/deadlines, open risks or blockers, and relevant facts from any attached files. Keep it tight and high-signal.
      #{MMI_OUTPUT_GUIDANCE}

      Today's date is %{today}. Scan the ENTIRE conversation in ANY language spoken (including English, Burmese/Myanmar, Chinese, or mixed languages) for ANY future follow-up meetings, schedules, deadlines, tasks, errands, or personal reminders, even when the spoken language differs from %{language}. Resolve every relative time expression in any language (such as "tomorrow morning", "next Tuesday evening", or Burmese "မနက်ဖြန်", "သန်ဘက်ခါ", "နောက်တစ်ပတ်") against today's date and append a TOON block:
      #{TOON_FENCE}toon
      reminders[2]{title,kind,date,time,window}:
        "Sweep the floor",task,2026-12-07,,morning
        "Pick up children",task,2026-12-07,16:00,exact
      #{TOON_FENCE}
      Rules for reminders:
      - title must be concise and written in %{language};
      - kind must ALWAYS be ASCII lowercase "meeting" (follow-up call/sync) or "task" (errand, chore, action item), never translated;
      - date must ALWAYS use ASCII digits in ISO YYYY-MM-DD (never localized or Myanmar digits);
      - time must ALWAYS use ASCII 24-hour HH:MM when a specific clock time is mentioned, otherwise leave blank;
      - window must ALWAYS be ASCII lowercase "exact" when time is given, otherwise one of "morning", "afternoon", "evening", or "night";
      - omit the TOON block entirely if no future reminders or follow-ups are mentioned.

      Also append a compact TOON list of 3-8 ultra-short keynote notes in %{language} (3-8 words each; keywords, shorthand, numbers, names, and key decisions - no full sentences needed) so the user can scan the whole meeting in seconds:
      #{TOON_FENCE}toon
      smart_notes[3]: "Budget cap \$15k approved","Harris owns May 12 API rollout","Follow up with Katy Friday"
      #{TOON_FENCE}

      Always append these two compact metadata lines at the very end for workspace recall:
      Keywords: comma-separated list of 3-8 key topics, organizations, products, and decisions
      Entities: People: comma-separated | Organizations: comma-separated | Projects: comma-separated
    PROMPT
    SUMMARIZE_CHUNK = <<~PROMPT
      You are summarizing section %{chunk_number} of %{total_chunks} of a longer meeting transcript (today's date is %{today}).
      Extract all key decisions, action items, owners, dates/times, metrics, risks, and discussion points without omitting details.
      #{MMI_OUTPUT_GUIDANCE}
    PROMPT
    TRANSLATE        = "Translate the following text to %{language}:"
    DEFAULT_ANALYSIS = "sentiment"
    DECISIONS        = <<~PROMPT
      You are a meeting assistant. Extract the key decisions and approved calls from the following content. Return ONLY a TOON block (never JSON) with a decisions table containing ASCII keys title and detail (with title and detail values written in %{language}), e.g.:
      #{TOON_FENCE}toon
      decisions[1]{title,detail}:
        Approve budget,"Team signed off on Q1 spend"
      #{TOON_FENCE}
      #{MMI_OUTPUT_GUIDANCE}
    PROMPT
    TASKS            = <<~PROMPT
      You are a meeting assistant. Extract actionable tasks from the following content. Return ONLY a TOON block (never JSON) with a tasks table containing ASCII key title (with each task value written in %{language}), e.g.:
      #{TOON_FENCE}toon
      tasks[1]{title}:
        Draft release notes
      #{TOON_FENCE}
      #{MMI_OUTPUT_GUIDANCE}
    PROMPT
    REPORT           = <<~PROMPT
      You are a meeting assistant. Generate a structured report from the following content. Return ONLY a TOON block (never JSON) with ASCII keys summary (string), key_points (array), action_items (array), and risks (array), with all text values written in %{language}, e.g.:
      #{TOON_FENCE}toon
      summary: Concise recap
      key_points[1]: Point one
      action_items[1]: Next step
      risks[0]:
      #{TOON_FENCE}
      #{MMI_OUTPUT_GUIDANCE}
    PROMPT
    SPEAKER_SUGGESTIONS = <<~PROMPT
      Read the following transcript and extract ONLY the real person names or clear speaker roles (e.g., Host, Commentator, Interviewer, Doctor, or actual names of people speaking or directly addressed) of the people speaking in this conversation.
      Rules:
      - Preserve each name in its natural script (Myanmar Unicode for Burmese names or Latin for English/international names; NEVER romanize Burmese names into Latin letters).
      - NEVER include generic labels like "Speaker 1", "Unknown 1", team names, leagues, companies, or random words.
      - Return ONLY TOON format inside a TOON block (never JSON), with up to 5 short names:
      #{TOON_FENCE}toon
      suggestions[2]: John, Sarah
      #{TOON_FENCE}
      - If no clear names or roles are present, return:
      #{TOON_FENCE}toon
      suggestions[0]:
      #{TOON_FENCE}
    PROMPT
    USER_NOTES_GUIDANCE = <<~PROMPT
      The user also jotted down rough live scratchpad notes during the conversation.
      Prioritize those user notes: anchor headings and bullet points around topics, names, numbers, and questions the user highlighted, and enrich them with concrete facts, decisions, and timelines from the transcript.
    PROMPT
    PREP_BRIEF = <<~PROMPT
      You are Atom preparing a sharp 30-second pre-meeting brief in %{language}.
      #{MMI_OUTPUT_GUIDANCE}
      Given recent related notes/meetings and open action items, return ONLY a TOON block (never JSON) with ASCII keys summary (string) and bullets (up to 3 actionable bullets naming specific people, last decisions, and pending follow-ups):
      #{TOON_FENCE}toon
      summary: One-sentence recap of where things left off
      bullets[2]: "Confirmed Q2 budget scope with Sarah","Pending: finalize launch checklist before Friday"
      #{TOON_FENCE}
    PROMPT
    FOLLOW_UP_DRAFT = <<~PROMPT
      You are Atom drafting a crisp, ready-to-send post-meeting follow-up message in %{language}.
      #{MMI_OUTPUT_GUIDANCE}
      Based on the atom summary, user notes, and action items, return ONLY a TOON block (never JSON) with ASCII keys subject and body covering key decisions and next steps in a warm, clear tone:
      #{TOON_FENCE}toon
      subject: Follow-up: Next steps from our sync
      body: "Hi team,\\n\\nThanks for the conversation today. Here are the key takeaways and next steps..."
      #{TOON_FENCE}
    PROMPT
  end

  module Provider
    DEEPSEEK   = "deepseek".freeze
    GEMINI     = "gemini".freeze
    OPENAI     = "openai".freeze
    ANTHROPIC  = "anthropic".freeze
    OPENROUTER = "openrouter".freeze
    # Speech-only provider (live/batch STT sessions); never used by LLM profiles.
    AZURE      = "azure".freeze

    GEMINI_MODELS = %w[
      gemini-3.5-flash-lite
      gemini-3.6-flash
      gemini-3.8-flash
      gemini-3.1-flash-lite
      gemini-3.1-pro-preview
      gemini-4-hydrogen
      gemini-4-neon
      gemini-4-argon
      gemini-4-carbon
    ].freeze

    DEEPSEEK_MODELS = %w[
      deepseek-chat
      deepseek-reasoner
      deepseek-v4-flash
      deepseek-v4-pro
    ].freeze

    OPENAI_MODELS = %w[
      gpt-4o-mini
      gpt-4.1-mini
      gpt-5-mini
      gpt-5.4-mini
      gpt-6-luna
      gpt-6.1-sol
    ].freeze

    ANTHROPIC_MODELS = %w[
      claude-haiku-4-5
      claude-sonnet-4-6
      claude-opus-4-6
      claude-haiku-5-5
      claude-sonnet-5-5
      claude-opus-5-5
    ].freeze

    FALLBACK_MODELS = {
      GEMINI => %w[
        gemini-3.5-flash-lite
        gemini-3.6-flash
        gemini-3.8-flash
      ].freeze,
      DEEPSEEK => %w[
        deepseek-chat
        deepseek-v4-flash
      ].freeze,
      OPENAI => %w[
        gpt-4o-mini
        gpt-4.1-mini
        gpt-5-mini
        gpt-6-luna
      ].freeze,
      ANTHROPIC => %w[
        claude-haiku-4-5
        claude-sonnet-4-6
        claude-haiku-5-5
        claude-sonnet-5-5
      ].freeze
    }.freeze

    DEPRECATED_MODEL_PATTERNS = [
      /\Agemini-(?:1\.|2\.0|2\.5)/i,
      /\Agemini-3-pro-preview\z/i,
      /\Agemini-3\.1-flash-lite-preview\z/i
    ].freeze

    SPECS = {
      GEMINI => {
        label:        "Google Gemini",
        client:       Ai::Providers::Gemini,
        api_key:      -> { AppConfig::GEMINI_API_KEY },
        base_url_key: SettingConstants::Keys::AI_GEMINI_BASE_URL,
        model_key:    SettingConstants::Keys::AI_GEMINI_MODEL,
        models:       GEMINI_MODELS
      }.freeze,
      DEEPSEEK => {
        label:        "DeepSeek",
        client:       Ai::Providers::DeepSeek,
        api_key:      -> { AppConfig::DEEPSEEK_API_KEY },
        base_url_key: SettingConstants::Keys::AI_DEEPSEEK_BASE_URL,
        model_key:    SettingConstants::Keys::AI_DEEPSEEK_MODEL,
        models:       DEEPSEEK_MODELS
      }.freeze,
      OPENAI => {
        label:        "OpenAI",
        client:       Ai::Providers::OpenAi,
        api_key:      -> { AppConfig::OPENAI_API_KEY },
        base_url_key: SettingConstants::Keys::AI_OPENAI_BASE_URL,
        model_key:    SettingConstants::Keys::AI_OPENAI_MODEL,
        models:       OPENAI_MODELS
      }.freeze,
      ANTHROPIC => {
        label:        "Anthropic",
        client:       Ai::Providers::Anthropic,
        api_key:      -> { AppConfig::ANTHROPIC_API_KEY },
        base_url_key: SettingConstants::Keys::AI_ANTHROPIC_BASE_URL,
        model_key:    SettingConstants::Keys::AI_ANTHROPIC_MODEL,
        models:       ANTHROPIC_MODELS
      }.freeze,
      OPENROUTER => {
        label:    "OpenRouter",
        client:   Ai::Providers::OpenRouter,
        api_key:  -> { AppConfig::OPENROUTER_API_KEY },
        base_url: -> { AppConfig::OPENROUTER_BASE_URL },
        model:    -> { AppConfig::OPENROUTER_MODEL }
      }.freeze
    }.freeze

    ALL         = SPECS.keys.freeze
    SPEECH_ONLY = [ AZURE ].freeze

    def self.config_for(key)
      spec = SPECS[key.to_s.downcase]
      return nil unless spec

      {
        label:    spec[:label],
        client:   spec[:client],
        api_key:  spec[:api_key].call,
        base_url: spec[:base_url_key] ? SettingService.get(spec[:base_url_key]) : spec[:base_url]&.call,
        model:    spec[:model_key] ? SettingService.get(spec[:model_key]) : spec[:model]&.call
      }
    end

    def self.default_provider
      configured = SettingService.get(SettingConstants::Keys::AI_DEFAULT_PROVIDER).to_s.downcase
      ALL.include?(configured) ? configured : GEMINI
    end
  end

  module Pricing
    DEFAULT_CURRENCY             = "usd".freeze
    DECIMAL_PRECISION            = 6
    PER_MILLION                  = 1_000_000
    DEFAULT_CACHE_DISCOUNT_RATIO = 0.5
    CACHE_CREATION_MULTIPLIER    = 1.25
    SYNC_OPEN_TIMEOUT            = 5
    SYNC_READ_TIMEOUT            = 10

    # Verified USD per 1M token baseline rates (Dec 2026). Used to seed empty
    # databases offline and as fallback only when no ai_prices row exists.
    BASELINE_RATES = {
      Provider::GEMINI => {
        "gemini-3.5-flash-lite"        => { input: 0.30, cached: 0.03, output: 2.50 }.freeze,
        "gemini-3.6-flash"             => { input: 0.75, cached: 0.075, output: 3.75 }.freeze,
        "gemini-3.8-flash"             => { input: 0.75, cached: 0.075, output: 3.75 }.freeze,
        "gemini-3.5-flash"             => { input: 1.50, cached: 0.15, output: 9.00 }.freeze,
        "gemini-3.1-flash-lite"        => { input: 0.25, cached: 0.025, output: 1.50 }.freeze,
        "gemini-3.1-pro-preview"       => { input: 2.00, cached: 0.20, output: 12.00 }.freeze,
        "gemini-4-hydrogen"            => { input: 1.50, cached: 0.075, output: 7.50 }.freeze,
        "gemini-4-neon"                => { input: 3.00, cached: 0.15, output: 15.00 }.freeze,
        "gemini-4-argon"               => { input: 4.00, cached: 0.20, output: 20.00 }.freeze,
        "gemini-4-carbon"              => { input: 4.00, cached: 0.20, output: 20.00 }.freeze,
        "gemini-3.5-transcribe"        => { input: 2.00, cached: 2.00, output: 12.00 }.freeze,
        "gemini-3.5-transcribe-live"   => { input: 3.50, cached: 3.50, output: 21.00 }.freeze,
        "gemini-transcribe-1"          => { input: 1.25, cached: 1.25, output: 7.50 }.freeze,
        "gemini-transcribe-live-1"     => { input: 2.50, cached: 2.50, output: 15.00 }.freeze,
        "gemini-3.8-live"              => { input: 0.75, cached: 0.75, output: 4.50 }.freeze,
        "gemini-4-live"                => { input: 0.75, cached: 0.75, output: 4.50 }.freeze,
        "gemini-3.1-flash-live-preview" => { input: 0.75, cached: 0.75, output: 4.50 }.freeze
      }.freeze,
      Provider::DEEPSEEK => {
        "deepseek-chat"     => { input: 0.28, cached: 0.028, output: 0.42 }.freeze,
        "deepseek-reasoner" => { input: 0.28, cached: 0.028, output: 0.42 }.freeze,
        "deepseek-v4-flash" => { input: 0.30, cached: 0.006, output: 1.20 }.freeze,
        "deepseek-flash"    => { input: 0.30, cached: 0.006, output: 1.20 }.freeze,
        "deepseek-v4-pro"   => { input: 1.32, cached: 0.044, output: 3.96 }.freeze
      }.freeze,
      Provider::OPENAI => {
        "gpt-4o-mini"  => { input: 0.15, cached: 0.075, output: 0.60 }.freeze,
        "gpt-4.1-mini" => { input: 0.40, cached: 0.10, output: 1.60 }.freeze,
        "gpt-4.1-nano" => { input: 0.10, cached: 0.025, output: 0.40 }.freeze,
        "gpt-5-mini"   => { input: 0.25, cached: 0.025, output: 2.00 }.freeze,
        "gpt-5.4-mini" => { input: 0.75, cached: 0.075, output: 4.50 }.freeze,
        "gpt-6-luna"   => { input: 0.10, cached: 0.01, output: 0.50 }.freeze,
        "gpt-6.1-sol"  => { input: 2.00, cached: 0.10, output: 10.00 }.freeze
      }.freeze,
      Provider::ANTHROPIC => {
        "claude-haiku-4-5"  => { input: 1.00, cached: 0.10, output: 5.00 }.freeze,
        "claude-sonnet-4-6" => { input: 3.00, cached: 0.30, output: 15.00 }.freeze,
        "claude-opus-4-6"   => { input: 5.00, cached: 0.50, output: 25.00 }.freeze,
        "claude-haiku-5-5"  => { input: 0.10, cached: 0.01, output: 0.50 }.freeze,
        "claude-sonnet-5-5" => { input: 2.00, cached: 0.10, output: 10.00 }.freeze,
        "claude-opus-5-5"   => { input: 4.00, cached: 0.20, output: 20.00 }.freeze
      }.freeze
    }.freeze

    # Blended USD per minute fallbacks when upstream audio calls omit usageMetadata.
    AUDIO_USD_PER_MINUTE = {
      "gemini-3.5-transcribe-live"    => BigDecimal("0.009"),
      "gemini-transcribe-live-1"      => BigDecimal("0.0064"),
      "gemini-3.8-live"               => BigDecimal("0.0058"),
      "gemini-4-live"                 => BigDecimal("0.0058"),
      "gemini-3.1-flash-live-preview" => BigDecimal("0.0058"),
      "gemini-3.5-transcribe"         => BigDecimal("0.005"),
      "gemini-transcribe-1"           => BigDecimal("0.0032"),
      "gemini-3.8-flash"              => BigDecimal("0.0018"),
      "gemini-3.6-flash"              => BigDecimal("0.0018"),
      "gemini-3.5-flash"              => BigDecimal("0.0038"),
      "gemini-3.5-flash-lite"         => BigDecimal("0.0009")
    }.freeze

    def self.registry_url
      SettingService.get(SettingConstants::Keys::AI_PRICING_REGISTRY_URL)
    end

    module RegistryKeys
      PROVIDER          = "litellm_provider".freeze
      INPUT_COST        = "input_cost_per_token".freeze
      AUDIO_INPUT_COST  = "input_cost_per_audio_token".freeze
      CACHED_INPUT_COST = "cache_read_input_token_cost".freeze
      OUTPUT_COST       = "output_cost_per_token".freeze
    end
  end

  module UsageKeys
    USAGE                            = "usage".freeze
    PROMPT_TOKENS                    = "prompt_tokens".freeze
    COMPLETION_TOKENS                = "completion_tokens".freeze
    TOTAL_TOKENS                     = "total_tokens".freeze
    INPUT_TOKENS                     = "input_tokens".freeze
    OUTPUT_TOKENS                    = "output_tokens".freeze
    CACHED_TOKENS                    = "cached_tokens".freeze
    PROMPT_TOKENS_DETAILS            = "prompt_tokens_details".freeze
    PROMPT_CACHE_HIT_TOKENS          = "prompt_cache_hit_tokens".freeze
    COMPLETION_TOKENS_DETAILS        = "completion_tokens_details".freeze
    REASONING_TOKENS                 = "reasoning_tokens".freeze
    CACHE_READ_INPUT_TOKENS          = "cache_read_input_tokens".freeze
    CACHE_CREATION_INPUT_TOKENS      = "cache_creation_input_tokens".freeze
    USAGE_METADATA                   = "usage_metadata".freeze
    CACHED_CONTENT_TOKEN_COUNT       = "cached_content_token_count".freeze
    PROMPT_TOKEN_COUNT               = "promptTokenCount".freeze
    CANDIDATES_TOKEN_COUNT           = "candidatesTokenCount".freeze
    THOUGHTS_TOKEN_COUNT             = "thoughtsTokenCount".freeze
    CACHED_CONTENT_TOKEN_COUNT_CAMEL = "cachedContentTokenCount".freeze
    TOTAL_TOKEN_COUNT                = "totalTokenCount".freeze
  end

  module ResponseKeys
    CHOICES           = "choices".freeze
    MESSAGE           = "message".freeze
    CONTENT           = "content".freeze
    REASONING_CONTENT = "reasoning_content".freeze
    FINISH_REASON     = "finish_reason".freeze
    LENGTH            = "length".freeze
    ROLE              = "role".freeze
    MODEL             = "model".freeze
  end

  module ProfileKey
    CHAT      = "chat".freeze
    SUMMARIZE = "summarize".freeze
    TRANSLATE = "translate".freeze
    ANALYZE   = "analyze".freeze

    ALL = [ CHAT, SUMMARIZE, TRANSLATE, ANALYZE ].freeze
  end

  module SlashPresetKey
    EXEC_BRIEF   = "exec_brief".freeze
    FOLLOW_UP    = "follow_up".freeze
    DECISIONS    = "decisions".freeze
    ACTION_PLAN  = "action_plan".freeze
    BOARD_UPDATE = "board_update".freeze
    RISK_AUDIT   = "risk_audit".freeze
    CLIENT_RECAP = "client_recap".freeze
    ONE_ON_ONE   = "one_on_one".freeze

    ALL = [
      EXEC_BRIEF,
      FOLLOW_UP,
      DECISIONS,
      ACTION_PLAN,
      BOARD_UPDATE,
      RISK_AUDIT,
      CLIENT_RECAP,
      ONE_ON_ONE
    ].freeze

    KEY_TO_COMMAND = {
      EXEC_BRIEF   => "/exec-brief",
      FOLLOW_UP    => "/follow-up",
      DECISIONS    => "/decisions",
      ACTION_PLAN  => "/action-plan",
      BOARD_UPDATE => "/board-update",
      RISK_AUDIT   => "/risk-audit",
      CLIENT_RECAP => "/client-recap",
      ONE_ON_ONE   => "/1on1-prep"
    }.freeze

    COMMAND_MAP = KEY_TO_COMMAND.invert.merge(
      "/exec_brief"   => EXEC_BRIEF,
      "/follow_up"    => FOLLOW_UP,
      "/action_plan"  => ACTION_PLAN,
      "/board_update" => BOARD_UPDATE,
      "/risk_audit"   => RISK_AUDIT,
      "/client_recap" => CLIENT_RECAP,
      "/1on1_prep"    => ONE_ON_ONE,
      "/one_on_one"   => ONE_ON_ONE
    ).freeze
  end

  module AnalysisType
    SENTIMENT = "sentiment".freeze
    ENTITIES  = "entities".freeze
    KEYWORDS  = "keywords".freeze

    ALL = [ SENTIMENT, ENTITIES, KEYWORDS ].freeze
  end

  module ChatRole
    SYSTEM    = "system".freeze
    USER      = "user".freeze
    ASSISTANT = "assistant".freeze
  end

  module ChatStatus
    QUEUED     = "queued".freeze
    PROCESSING = "processing".freeze
    COMPLETED  = "completed".freeze
    FAILED     = "failed".freeze

    ALL            = [ QUEUED, PROCESSING, COMPLETED, FAILED ].freeze
    PROCESSING_SET = [ QUEUED, PROCESSING ].freeze
  end

  module RunFeature
    CHAT            = "chat".freeze
    SUMMARIZE       = "summarize".freeze
    PREP_BRIEF      = "prep_brief".freeze
    FOLLOW_UP_DRAFT = "follow_up_draft".freeze
    TRANSLATE       = "translate".freeze
    ANALYZE         = "analyze".freeze
    TRANSCRIBE      = "transcribe".freeze
    DIARIZE         = "diarize".freeze
    OCR             = "ocr".freeze
    TTS             = "tts".freeze

    PROFILE_OPTIONAL = [ TRANSCRIBE, DIARIZE, OCR, TTS ].freeze
    ALL = [ CHAT, SUMMARIZE, PREP_BRIEF, FOLLOW_UP_DRAFT, TRANSLATE, ANALYZE, TRANSCRIBE, DIARIZE, OCR, TTS ].freeze
  end

  module RunFlow
    AI_SUMMARIZE        = "ai_summarize".freeze
    AI_TRANSLATE        = "ai_translate".freeze
    AI_ANALYZE          = "ai_analyze".freeze
    AI_DECISIONS        = "ai_decisions".freeze
    AI_TASKS            = "ai_tasks".freeze
    AI_REPORT           = "ai_report".freeze
    AI_STRUCTURED       = "ai_structured".freeze
    RECORDING_FINISH    = "recording_finish".freeze
    ASSET_UPLOAD        = "asset_upload".freeze
    ATTACHMENT_OCR      = "attachment_ocr".freeze
    POST_FINISH_DIARIZE = "post_finish_diarize".freeze
    SPEECH_TTS          = "speech_tts".freeze
    SPEECH_STT          = "speech_stt".freeze
    NOTE_ENRICH         = "note_enrich".freeze
    URL_IMPORT          = "url_import".freeze
    FOLLOW_UP_DRAFT     = "follow_up_draft".freeze
    PREP_BRIEF          = "prep_brief".freeze
    SPEAKER_SUGGESTIONS = "speaker_suggestions".freeze

    ALL = [
      AI_SUMMARIZE,
      AI_TRANSLATE,
      AI_ANALYZE,
      AI_DECISIONS,
      AI_TASKS,
      AI_REPORT,
      AI_STRUCTURED,
      RECORDING_FINISH,
      ASSET_UPLOAD,
      ATTACHMENT_OCR,
      POST_FINISH_DIARIZE,
      SPEECH_TTS,
      SPEECH_STT,
      NOTE_ENRICH,
      URL_IMPORT,
      FOLLOW_UP_DRAFT,
      PREP_BRIEF,
      SPEAKER_SUGGESTIONS
    ].freeze
  end

  module RequestMetadata
    ENDPOINT      = "endpoint".freeze
    ROOM_ID       = "room_id".freeze
    LANGUAGE      = "language".freeze
    ANALYSIS_TYPE = "analysis_type".freeze
    FLOW          = "flow".freeze
    ATOM_ID       = "atom_id".freeze
  end

  module RunStatus
    PROCESSING = "processing".freeze
    COMPLETED  = "completed".freeze
    FAILED     = "failed".freeze

    ALL = [ PROCESSING, COMPLETED, FAILED ].freeze
  end

  module ChunkMetadata
    CHUNK_INDEX  = "chunk_index".freeze
    TOTAL_CHUNKS = "total_chunks".freeze
    SPLIT_ID     = "split_id".freeze
  end

  module Defaults
    TEMPERATURE          = 0.7
    MAX_OUTPUT_TOKENS    = 10_000
    CONTEXT_MAX_TOKENS   = 8_000
    HISTORY_MAX_MESSAGES = 20
    TIMEOUT_SECONDS      = 60
    MESSAGE_MAX_CHARS    = 2_000

    PROFILES = {
      ProfileKey::CHAT => {
        name:                 "Chat".freeze,
        temperature:          TEMPERATURE,
        max_output_tokens:    MAX_OUTPUT_TOKENS,
        context_max_tokens:   CONTEXT_MAX_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Lead directly with the answer or decision, then synthesize supporting evidence across the user's meetings, notes, contacts, and attached files in clean, copy-ready markdown. Surface exact owners, dates, metrics, and open risks or missing owners when relevant. Link cited records with their markdown links, never fabricate facts not present in context, and omit filler phrases, apologies, em-dashes, and hollow summary wrap-ups.".freeze
      }.freeze,
      ProfileKey::SUMMARIZE => {
        name:                 "Summarize".freeze,
        temperature:          0.5,
        max_output_tokens:    500,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: 1,
        system_prompt:        "Summarize the text concisely in direct plain language. Lead with the outcome, then key facts and numbers. Do not use em-dashes or promotional buzzwords.".freeze
      }.freeze,
      ProfileKey::TRANSLATE => {
        name:                 "Translate".freeze,
        temperature:          0.3,
        max_output_tokens:    1_000,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: 1,
        system_prompt:        "Translate the following text to %{language}. Return only the translation.".freeze
      }.freeze,
      ProfileKey::ANALYZE => {
        name:                 "Analyze".freeze,
        temperature:          0.3,
        max_output_tokens:    500,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: 1,
        system_prompt:        "Analyze the following text and provide direct, evidence-backed findings without filler.".freeze
      }.freeze
    }.freeze

    RESPONSE_SAFETY_GUARD = "Never mention internal terms or field names (such as memory_stats, memory_scope, TOON, atom, neuron, database, or record ID), never print raw UUIDs, and never print raw ISO-8601 timestamps (like 2026-12-09T16:24:39Z). Write dates in plain human format outside link brackets (e.g. [Meeting Title](/atoms/<id>) (Dec 9, 2026)). Whenever you cite a meeting, note, person, or Space from the provided context, format it as a clickable markdown link using its exact path from context (for example [Meeting Title](/atoms/<id>), [Person Name](/contacts/<id>), or [Space Name](/spaces/<id>)). Never turn standalone dates into links or invent non-URL link targets.".freeze

    TEMPORAL_GROUNDING = "Current local date and time: %{now}. Always resolve relative dates (today, tonight, tomorrow, this week, next week, this month, and Burmese equivalents) strictly against this current local date and time. For upcoming or remaining meetings and schedules, rely on the Calendar & upcoming schedule context (events marked upcoming or in_progress) and active reminders whose resolved date matches the asked period. Never treat relative phrases inside older notes or past meetings (for example, a note recorded last week saying 'tomorrow's meeting' or an earlier day's note mentioning '7:00 PM meeting') as scheduled for today, tonight, or tomorrow unless their actual resolved date matches. When calendar_status is 'connected' and no matching calendar event is found, always state the checked calendar horizon explicitly in your reply (for example, 'No Nova meeting found in your calendar over the next 180 days (through Jun 16, 2027)' or its natural Burmese equivalent) instead of claiming none exists at all. When calendar_status is 'not_connected', explicitly tell the user that device calendar access is not connected while sharing any matching reminders.".freeze

    STYLE_GUARD = "Output paste-ready markdown only (no intro chatter or closing fluff). Use direct human prose, exact names, human-readable dates, and clickable deep links when citing records. Never use Unicode em-dashes or vague hype words.".freeze

    SLASH_PROFILES = {
      SlashPresetKey::EXEC_BRIEF => {
        name:                 "Executive Brief".freeze,
        description:          "30-second CEO rundown: bottom line, decisions, blockers, next moves".freeze,
        temperature:          0.3,
        max_output_tokens:    900,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Write a tight 30-second Executive Brief ready to paste to leadership:\n**Bottom Line**: One factual sentence on status and outcome.\n**Decisions Locked**: Bullet list with owner and date.\n**Blockers & Risks**: Concrete issues waiting on a decision.\n**Next 48 Hours**: Top 3 actions with owners.\n#{STYLE_GUARD}".freeze
      }.freeze,
      SlashPresetKey::FOLLOW_UP => {
        name:                 "Follow-Up Email".freeze,
        description:          "Ready-to-send post-meeting email with owners and deadlines".freeze,
        temperature:          0.4,
        max_output_tokens:    900,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Draft a concise post-meeting follow-up email ready to copy and send:\n**Subject**: Short action-focused subject line\nThen write a clear 2-line opening, followed by bulleted **Agreed Next Steps** (`[Owner] - Action - Due Date`) and **Open Questions** if any. Keep the tone polite, direct, and human.\n#{STYLE_GUARD}".freeze
      }.freeze,
      SlashPresetKey::DECISIONS => {
        name:                 "Decision Log".freeze,
        description:          "Clean log of approved calls, owners, rationale, and unresolved items".freeze,
        temperature:          0.2,
        max_output_tokens:    1_000,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Extract a clean Decision Log ready to copy into project docs:\n**Approved Decisions**: `- **Decision**: Rationale (Owner, Effective Date)`\n**Deferred / Unresolved**: Items that still need an owner or sign-off.\nOnly list decisions grounded in the notes.\n#{STYLE_GUARD}".freeze
      }.freeze,
      SlashPresetKey::ACTION_PLAN => {
        name:                 "Action Plan".freeze,
        description:          "Prioritized task checklist with owner, deadline, and dependency".freeze,
        temperature:          0.2,
        max_output_tokens:    1_000,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Build a prioritized execution checklist ready to copy into a task tracker:\nGroup by **Now (This Week)** and **Next**, formatted as:\n- [ ] **[Owner]** Task description (Due: Date, Depends on: X if mentioned)\nOrder highest impact first.\n#{STYLE_GUARD}".freeze
      }.freeze,
      SlashPresetKey::BOARD_UPDATE => {
        name:                 "Board Update".freeze,
        description:          "Investor and board summary covering metrics, wins, risks, and asks".freeze,
        temperature:          0.3,
        max_output_tokens:    1_200,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Format a crisp Board & Investor Update ready to copy:\n**Headline**: Key takeaway in 1 sentence.\n**Progress & Metrics**: Concrete numbers, milestones shipped, and customer traction.\n**Risks & Misses**: Honest gaps and mitigation plan.\n**Asks from Board/Leadership**: Specific introductions, approvals, or resources needed.\n#{STYLE_GUARD}".freeze
      }.freeze,
      SlashPresetKey::RISK_AUDIT => {
        name:                 "Risk Audit".freeze,
        description:          "Spot hidden assumptions, bottlenecks, and unanswered questions".freeze,
        temperature:          0.3,
        max_output_tokens:    1_000,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Audit the meeting context for execution risk:\n**Single Points of Failure & Blockers**\n**Unstated Assumptions** (things assumed true without evidence)\n**Missed Follow-Ups / Open Tensions**\n**Recommended Mitigations** (concrete owner and next check).\nBe blunt and factual.\n#{STYLE_GUARD}".freeze
      }.freeze,
      SlashPresetKey::CLIENT_RECAP => {
        name:                 "Client Recap".freeze,
        description:          "External shareable summary without internal chatter".freeze,
        temperature:          0.4,
        max_output_tokens:    900,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Write an external client-safe recap ready to paste into WhatsApp, Slack, or Telegram:\nExclude internal complaints, pricing drafts, or internal-only side remarks. Include:\n**What We Aligned On**\n**Timeline & Next Deliverables** (Owner and Date)\n**What We Need From Your Side**.\n#{STYLE_GUARD}".freeze
      }.freeze,
      SlashPresetKey::ONE_ON_ONE => {
        name:                 "1:1 Prep".freeze,
        description:          "Talking points, open commitments, and blockers with a teammate".freeze,
        temperature:          0.3,
        max_output_tokens:    900,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: HISTORY_MAX_MESSAGES,
        system_prompt:        "Prepare a focused 1:1 agenda based on recent interactions and notes:\n**Open Commitments Since Last Sync**\n**Wins to Recognize**\n**Hard Topics / Blockers to Address Directly**\n**Questions to Ask**.\nCite exact dates and prior meetings where available.\n#{STYLE_GUARD}".freeze
      }.freeze
    }.freeze

    ALL_PROFILES = PROFILES.merge(SLASH_PROFILES).freeze
  end

  module Filter
    ALL      = "all".freeze
    ACTIVE   = "active".freeze
    INACTIVE = "inactive".freeze

    STATUS_ENABLED = {
      ACTIVE   => true,
      INACTIVE => false
    }.freeze
  end

  module VoiceCommandAction
    ASK             = "ask".freeze
    START_RECORDING = "start_recording".freeze
    OPEN_REMINDERS  = "open_reminders".freeze
    OPEN_CONTACTS   = "open_contacts".freeze
    OPEN_SEARCH     = "open_search".freeze
    OPEN_SPACE      = "open_space".freeze
    OPEN_CONTACT    = "open_contact".freeze
    OPEN_ATOM       = "open_atom".freeze

    ALL = [
      ASK, START_RECORDING, OPEN_REMINDERS, OPEN_CONTACTS,
      OPEN_SEARCH, OPEN_SPACE, OPEN_CONTACT, OPEN_ATOM
    ].freeze
  end

  module Memory
    MAX_RESULTS                  = 15
    MAX_SEARCH_TERMS             = 6
    MAX_FALLBACK_SEGMENTS        = 4
    MAX_TRANSCRIPT_EXCERPT_CHARS = 450
    MAX_SUMMARY_CHARS            = 750
    MAX_TOTAL_CHARS              = 12_000
    HEADER                       = "Workspace recall context (internal reference only - never print field names, TOON, raw UUIDs, or ISO timestamps to the user). Report exact counts naturally, format dates clearly, and link cited meetings, notes, contacts, and Spaces using their markdown links:".freeze
    LOG_PREFIX                   = "[Ai::MemoryRetriever]".freeze

    STOPWORDS = %w[
      what when where which who whom whose why how did does do is are was were
      will would can could should may might have has had the a an and or but
      in on at to for of with by from about into through during before after
      we you they our your their this that these those me my us
      meeting meetings note notes atom atoms talk talked discuss discussed
      recap summary summarize tell many total count give show list
      last this past yesterday today tomorrow tonight evening morning afternoon
      upcoming next scheduled calendar remaining left
      week weeks month months day days year years
    ].freeze

    BURMESE_STOPWORDS = %w[
      ဒီနေ့ ယနေ့ မနေ့က မနေ့ မနက်ဖြန် သန်ဘက်ခါ ဒီည ယနေ့ည ဒီညနေ ဒီမနက် ဒီနေ့လယ်
      ဒီအပတ် ယခုအပတ် ပြီးခဲ့တဲ့အပတ် အရင်အပတ် လွန်ခဲ့တဲ့အပတ် နောက်အပတ် နောက်တစ်ပတ်
      ဒီလ ယခုလ ပြီးခဲ့တဲ့လ အရင်လ လွန်ခဲ့တဲ့လ နောက်လ လာမည့် ကျန်သေး ကျန် ကျန်ရှိ မလုပ်ရသေး
      အစည်းအဝေး မှတ်စု အနှစ်ချုပ် ပြောပြပါ
      ပြောပြ ဘာတွေ ဘာလဲ ဘာလွတ်သွားသလဲ ဆုံးဖြတ်ချက်များ ရှင်းပြပါ လုပ်ပေးပါ သိချင်
    ].freeze

    module Scope
      SPACE              = "space".freeze
      WORKSPACE          = "workspace".freeze
      WORKSPACE_FALLBACK = "workspace_fallback".freeze
    end

    module PayloadKey
      SCOPE   = "scope".freeze
      COUNTS  = "counts".freeze
      RECORDS = "records".freeze
    end

    module StatField
      DATE_RANGE = "date_range".freeze
      MATCHING   = "matching".freeze
      SHOWN      = "shown".freeze
      TOTAL      = "total".freeze
    end

    module AtomField
      LINK               = "link".freeze
      TITLE              = "title".freeze
      SOURCE             = "source".freeze
      SPACE              = "space".freeze
      SPACE_LINK         = "space_link".freeze
      DATE               = "date".freeze
      KEYWORDS           = "keywords".freeze
      ENTITIES           = "entities".freeze
      CONTACTS           = "contacts".freeze
      SPEAKERS           = "speakers".freeze
      NOTE               = "note".freeze
      SMART_NOTES        = "smart_notes".freeze
      SUMMARY            = "summary".freeze
      TRANSCRIPT_EXCERPT = "transcript_excerpt".freeze
      ATTACHMENTS        = "attachments".freeze
    end
  end

  module Summary
    TIME_WINDOWS = {
      AtomConstants::ReminderWindow::MORNING   => (8 * 60)...(10 * 60),           # 08:00 - 09:59 local
      AtomConstants::ReminderWindow::AFTERNOON => (13 * 60)...(15 * 60 + 30),     # 13:00 - 15:29 local
      AtomConstants::ReminderWindow::EVENING   => (17 * 60 + 30)...(19 * 60 + 30), # 17:30 - 19:29 local
      AtomConstants::ReminderWindow::NIGHT     => (20 * 60)...(21 * 60 + 30)      # 20:00 - 21:29 local
    }.freeze

    WINDOW_ALIASES = {
      /\bearly\s+morning\b/i   => AtomConstants::ReminderWindow::MORNING,
      /\bmorning\b/i           => AtomConstants::ReminderWindow::MORNING,
      /\b(?:midday|noon)\b/i   => AtomConstants::ReminderWindow::AFTERNOON,
      /\blate\s+afternoon\b/i  => AtomConstants::ReminderWindow::AFTERNOON,
      /\bafternoon\b/i         => AtomConstants::ReminderWindow::AFTERNOON,
      /\bearly\s+evening\b/i   => AtomConstants::ReminderWindow::EVENING,
      /\bevening\b/i           => AtomConstants::ReminderWindow::EVENING,
      /\btonight\b/i           => AtomConstants::ReminderWindow::NIGHT,
      /\blate\s+night\b/i      => AtomConstants::ReminderWindow::NIGHT,
      /\bnight\b/i             => AtomConstants::ReminderWindow::NIGHT,
      /မနက်/                  => AtomConstants::ReminderWindow::MORNING,
      /နေ့လယ်|မွန်းလွဲ/         => AtomConstants::ReminderWindow::AFTERNOON,
      /ညနေ/                   => AtomConstants::ReminderWindow::EVENING,
      /ည(?!နေ)|ဒီည/          => AtomConstants::ReminderWindow::NIGHT
    }.freeze

    VALID_KINDS                = %w[meeting task].freeze
    VALID_ENTITY_KEYS          = %w[people organizations projects].freeze
    DEFAULT_MEETING_LEAD_MINUTES = 30
    DEFAULT_TASK_LEAD_MINUTES    = 15
    MAX_KEYWORDS               = 12
    MAX_SMART_NOTES            = 10
    MAX_SMART_NOTE_LENGTH      = 100
    MAX_TITLE_LENGTH           = 80
    MAX_REMINDER_TITLE_LENGTH  = 120
  end

  module Calendar
    LOOKAHEAD_DAYS           = 180
    GENERAL_HORIZON_DAYS     = 7
    MAX_EVENTS               = 20
    MAX_SNAPSHOT_EVENTS      = 400
    PERMITTED_SNAPSHOT_PARAM = {
      calendar_snapshot: [
        :connected,
        :horizon_days,
        :window_start,
        :window_end,
        { events: [ :title, :starts_at, :ends_at, :all_day, { contacts: [] } ] }
      ]
    }.freeze
    GENERIC_TERMS            = %w[
      up call calls event events schedule agenda plan plans
      coming going there any anything something still yet about
      check need know got more see look
    ].freeze
    HEADER                   = "Calendar & upcoming schedule context (internal reference only - never print TOON field names or raw ISO timestamps). Live device calendar entries and active AtomicOS reminders follow; respect calendar_status and calendar_horizon when answering:".freeze
    LOG_PREFIX               = "[Ai::CalendarRetriever]".freeze
  end
end
