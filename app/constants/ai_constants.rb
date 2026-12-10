# frozen_string_literal: true

# app/constants/ai_constants.rb
module AiConstants
  module AiPrompt
    TOON_FENCE         = "\x60\x60\x60"
    SUMMARIZE          = "Summarize the following text concisely:"
    SUMMARIZE_MARKDOWN = <<~PROMPT
      Summarize the following content into a concise, scannable markdown summary. Use a short bold heading, bullet points for key facts, and bold for important terms and numbers. Keep it tight.
      Write ALL explanations, headings, and bullet points in %{language}, regardless of what language(s) were spoken in the meeting.
      Preserve important original-language technical terms, proper nouns, product/brand names, numbers, and key phrases accurately in their original language/script where helpful for the record (e.g., keep key English terms in a Burmese summary, or key original-language phrases in an English summary).

      Today's date is %{today}. If the conversation mentions ANY future follow-up meetings, tasks, errands, or personal reminders (including relative expressions like "tomorrow morning", "next Tuesday evening", "tonight", "this Friday", or "Saturday at 4pm"), resolve each against today's date and append a TOON block:
      #{TOON_FENCE}toon
      reminders[2]{title,kind,date,time,window}:
        "Sweep the floor",task,2026-12-07,,morning
        "Pick up children",task,2026-12-07,16:00,exact
      #{TOON_FENCE}
      Rules for reminders:
      - kind is meeting (follow-up call/sync) or task (errand, chore, action item);
      - date is YYYY-MM-DD (or a relative phrase like "tomorrow morning" / "next Tuesday evening" if exact calendar arithmetic is uncertain);
      - time is 24-hour HH:MM when an exact hour is spoken, otherwise leave blank;
      - window is exact when time is given, otherwise one of morning, afternoon, evening, night;
      - omit the TOON block entirely if no future reminders or follow-ups are mentioned.

      Always append these two compact metadata lines at the very end for workspace recall:
      Keywords: comma-separated list of 3-8 key topics, organizations, products, and decisions
      Entities: People: comma-separated | Organizations: comma-separated | Projects: comma-separated
    PROMPT
    SUMMARIZE_CHUNK = <<~PROMPT
      You are summarizing section %{chunk_number} of %{total_chunks} of a longer meeting transcript (today's date is %{today}).
      Extract all key decisions, action items, dates/times, metrics, and discussion points without omitting details.
      Write ALL explanations and bullet points in %{language}, regardless of the spoken language(s), while accurately preserving important original-language technical terms, proper nouns, product names, numbers, and key quotes/phrases for the record.
    PROMPT
    TRANSLATE        = "Translate the following text to %{language}:"
    DEFAULT_ANALYSIS = "sentiment"
    DECISIONS        = <<~PROMPT
      You are a meeting assistant. Extract the key decisions and action items from the following content. Return ONLY a TOON block (never JSON) with a decisions table containing title (the decision) and detail (context), e.g.:
      #{TOON_FENCE}toon
      decisions[1]{title,detail}:
        Approve budget,"Team signed off on Q1 spend"
      #{TOON_FENCE}
    PROMPT
    TASKS            = <<~PROMPT
      You are a meeting assistant. Extract actionable tasks from the following content. Return ONLY a TOON block (never JSON) with a tasks table containing title (the task), e.g.:
      #{TOON_FENCE}toon
      tasks[1]{title}:
        Draft release notes
      #{TOON_FENCE}
    PROMPT
    REPORT           = <<~PROMPT
      You are a meeting assistant. Generate a structured report from the following content. Return ONLY a TOON block (never JSON) with summary (string), key_points (array), action_items (array), and risks (array), e.g.:
      #{TOON_FENCE}toon
      summary: Concise recap
      key_points[1]: Point one
      action_items[1]: Next step
      risks[0]:
      #{TOON_FENCE}
    PROMPT
    SPEAKER_SUGGESTIONS = <<~PROMPT
      Read the following transcript and extract ONLY the real person names or clear speaker roles (e.g., Host, Commentator, Interviewer, Doctor, or actual names of people speaking or directly addressed) of the people speaking in this conversation.
      Rules:
      - Match the language of the transcript (Burmese or English).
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
      Given recent related notes/meetings and open action items, return ONLY a TOON block (never JSON) with a concise overview summary and up to 3 actionable bullets (specific names, last decisions, pending follow-ups):
      #{TOON_FENCE}toon
      summary: One-sentence recap of where things left off
      bullets[2]: "Confirmed Q2 budget scope with Sarah","Pending: finalize launch checklist before Friday"
      #{TOON_FENCE}
    PROMPT
    FOLLOW_UP_DRAFT = <<~PROMPT
      You are Atom drafting a crisp, ready-to-send post-meeting follow-up message in %{language}.
      Based on the atom summary, user notes, and action items, return ONLY a TOON block (never JSON) with a concise subject line and warm, clear body covering key decisions and next steps:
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
      gemini-3.5-flash
      gemini-3.1-flash-lite
      gemini-3.1-pro-preview
    ].freeze

    DEEPSEEK_MODELS = %w[
      deepseek-chat
      deepseek-reasoner
      deepseek-v4-flash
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
      ].freeze,
      ANTHROPIC => %w[
        claude-3-5-haiku-latest
        claude-3-5-sonnet-latest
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
        model_key:    SettingConstants::Keys::AI_OPENAI_MODEL
      }.freeze,
      ANTHROPIC => {
        label:        "Anthropic",
        client:       Ai::Providers::Anthropic,
        api_key:      -> { AppConfig::ANTHROPIC_API_KEY },
        base_url_key: SettingConstants::Keys::AI_ANTHROPIC_BASE_URL,
        model_key:    SettingConstants::Keys::AI_ANTHROPIC_MODEL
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
    SYNC_OPEN_TIMEOUT            = 5
    SYNC_READ_TIMEOUT            = 10

    def self.registry_url
      SettingService.get(SettingConstants::Keys::AI_PRICING_REGISTRY_URL)
    end

    module RegistryKeys
      PROVIDER          = "litellm_provider".freeze
      INPUT_COST        = "input_cost_per_token".freeze
      CACHED_INPUT_COST = "cache_read_input_token_cost".freeze
      OUTPUT_COST       = "output_cost_per_token".freeze
    end
  end

  module UsageKeys
    USAGE                      = "usage".freeze
    PROMPT_TOKENS              = "prompt_tokens".freeze
    COMPLETION_TOKENS          = "completion_tokens".freeze
    TOTAL_TOKENS               = "total_tokens".freeze
    CACHED_TOKENS              = "cached_tokens".freeze
    PROMPT_TOKENS_DETAILS      = "prompt_tokens_details".freeze
    CACHE_READ_INPUT_TOKENS    = "cache_read_input_tokens".freeze
    USAGE_METADATA             = "usage_metadata".freeze
    CACHED_CONTENT_TOKEN_COUNT = "cached_content_token_count".freeze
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

    ALL = [ CHAT, SUMMARIZE, PREP_BRIEF, FOLLOW_UP_DRAFT, TRANSLATE, ANALYZE, TRANSCRIBE ].freeze
  end

  module RequestMetadata
    ENDPOINT      = "endpoint".freeze
    ROOM_ID       = "room_id".freeze
    LANGUAGE      = "language".freeze
    ANALYSIS_TYPE = "analysis_type".freeze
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
        system_prompt:        nil
      }.freeze,
      ProfileKey::SUMMARIZE => {
        name:                 "Summarize".freeze,
        temperature:          0.5,
        max_output_tokens:    500,
        context_max_tokens:   MAX_OUTPUT_TOKENS,
        history_max_messages: 1,
        system_prompt:        "Summarize the following text concisely.".freeze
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
        system_prompt:        "Analyze the following text and provide concise insights.".freeze
      }.freeze
    }.freeze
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

  module Memory
    MAX_RESULTS                  = 6
    MAX_SEARCH_TERMS             = 6
    MAX_FALLBACK_SEGMENTS        = 4
    MAX_TRANSCRIPT_EXCERPT_CHARS = 500
    MAX_SUMMARY_CHARS            = 900
    HEADER                       = "Relevant meeting & note memory (TOON):".freeze
    LOG_PREFIX                   = "[Ai::MemoryRetriever]".freeze

    STOPWORDS = %w[
      what when where which who whom whose why how did does do is are was were
      will would can could should may might have has had the a an and or but
      in on at to for of with by from about into through during before after
      we you they our your their this that these those me my us
    ].freeze

    module Scope
      NEURON    = "neuron".freeze
      WORKSPACE = "workspace".freeze
    end

    module PayloadKey
      MEMORY_SCOPE = "memory_scope".freeze
      MEETINGS     = "meetings".freeze
    end

    module AtomField
      ID                 = "id".freeze
      TITLE              = "title".freeze
      SOURCE             = "source".freeze
      DATE               = "date".freeze
      KEYWORDS           = "keywords".freeze
      ENTITIES           = "entities".freeze
      NOTE               = "note".freeze
      SUMMARY            = "summary".freeze
      TRANSCRIPT_EXCERPT = "transcript_excerpt".freeze
    end
  end

  module Summary
    TIME_WINDOWS = {
      "morning"   => (8 * 60)...(10 * 60),           # 08:00 – 09:59 local
      "afternoon" => (13 * 60)...(15 * 60 + 30),     # 13:00 – 15:29 local
      "evening"   => (17 * 60 + 30)...(19 * 60 + 30), # 17:30 – 19:29 local
      "night"     => (20 * 60)...(21 * 60 + 30)      # 20:00 – 21:29 local
    }.freeze

    WINDOW_ALIASES = {
      /\bearly\s+morning\b/i   => "morning",
      /\bmorning\b/i           => "morning",
      /\b(?:midday|noon)\b/i   => "afternoon",
      /\blate\s+afternoon\b/i  => "afternoon",
      /\bafternoon\b/i         => "afternoon",
      /\bearly\s+evening\b/i   => "evening",
      /\bevening\b/i           => "evening",
      /\btonight\b/i           => "night",
      /\blate\s+night\b/i      => "night",
      /\bnight\b/i             => "night"
    }.freeze

    VALID_KINDS                = %w[meeting task].freeze
    VALID_ENTITY_KEYS          = %w[people organizations projects].freeze
    DEFAULT_MEETING_LEAD_MINUTES = 30
    DEFAULT_TASK_LEAD_MINUTES    = 15
    MAX_KEYWORDS               = 12
    MAX_TITLE_LENGTH           = 80
    MAX_REMINDER_TITLE_LENGTH  = 120
  end
end
