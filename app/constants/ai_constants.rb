# frozen_string_literal: true

# app/constants/ai_constants.rb
module AiConstants
  module AiPrompt
    SUMMARIZE          = "Summarize the following text concisely:".freeze
    SUMMARIZE_MARKDOWN = <<~PROMPT.freeze
      Summarize the following content into a concise, scannable markdown summary. Use a short bold heading, bullet points for key facts, and bold for important terms and numbers. Keep it tight.
      Write ALL explanations, headings, and bullet points in %{language}, regardless of what language(s) were spoken in the meeting.
      Preserve important original-language technical terms, proper nouns, product/brand names, numbers, and key phrases accurately in their original language/script where helpful for the record (e.g., keep key English terms in a Burmese summary, or key original-language phrases in an English summary).

      Today's date is %{today}. If the conversation mentions when the NEXT meeting will happen — an explicit date, or a relative day such as "next Tuesday" or "tomorrow" — resolve it against today's date and append EXACTLY ONE final line in this exact format:
      Next meeting: YYYY-MM-DD HH:MM
      Use 24-hour time; if only a date is known, use 09:00. If no next meeting is mentioned, do NOT add this line.
    PROMPT
    SUMMARIZE_CHUNK = <<~PROMPT.freeze
      You are summarizing section %{chunk_number} of %{total_chunks} of a longer meeting transcript (today's date is %{today}).
      Extract all key decisions, action items, dates/times, metrics, and discussion points without omitting details.
      Write ALL explanations and bullet points in %{language}, regardless of the spoken language(s), while accurately preserving important original-language technical terms, proper nouns, product names, numbers, and key quotes/phrases for the record.
    PROMPT
    TRANSLATE        = "Translate the following text to %{language}:".freeze
    DEFAULT_ANALYSIS = "sentiment".freeze
    DECISIONS        = "You are a meeting assistant. Extract the key decisions and action items from the following content. Return ONLY a JSON object with a 'decisions' array; each item has 'title' (the decision) and 'detail' (context). No text outside the JSON.".freeze
    TASKS            = "You are a meeting assistant. Extract actionable tasks from the following content. Return ONLY a JSON object with a 'tasks' array; each item has 'title' (the task). No text outside the JSON.".freeze
    REPORT           = "You are a meeting assistant. Generate a structured report from the following content. Return ONLY a JSON object with 'summary' (string), 'key_points' (array of strings), 'action_items' (array of strings), and 'risks' (array of strings). No text outside the JSON.".freeze
  end

  module Provider
    DEEPSEEK   = "deepseek".freeze
    GEMINI     = "gemini".freeze
    OPENAI     = "openai".freeze
    ANTHROPIC  = "anthropic".freeze
    OPENROUTER = "openrouter".freeze
    # Speech-only provider (live/batch STT sessions); never used by LLM profiles.
    AZURE      = "azure".freeze

    CONFIG = {
      DEEPSEEK => {
        label:    "DeepSeek",
        client:   Ai::Providers::DeepSeek,
        api_key:  AppConfig::DEEPSEEK_API_KEY,
        base_url: AppConfig::DEEPSEEK_BASE_URL,
        model:    AppConfig::DEEPSEEK_MODEL
      }.freeze,
      GEMINI => {
        label:    "Google Gemini",
        client:   Ai::Providers::Gemini,
        api_key:  AppConfig::GEMINI_API_KEY,
        base_url: AppConfig::GEMINI_OPENAI_BASE_URL,
        model:    AppConfig::GEMINI_MODEL
      }.freeze,
      OPENAI => {
        label:    "OpenAI",
        client:   Ai::Providers::OpenAi,
        api_key:  AppConfig::OPENAI_API_KEY,
        base_url: AppConfig::OPENAI_BASE_URL,
        model:    AppConfig::OPENAI_MODEL
      }.freeze,
      ANTHROPIC => {
        label:    "Anthropic",
        client:   Ai::Providers::Anthropic,
        api_key:  AppConfig::ANTHROPIC_API_KEY,
        base_url: AppConfig::ANTHROPIC_BASE_URL,
        model:    AppConfig::ANTHROPIC_MODEL
      }.freeze,
      OPENROUTER => {
        label:    "OpenRouter",
        client:   Ai::Providers::OpenRouter,
        api_key:  AppConfig::OPENROUTER_API_KEY,
        base_url: AppConfig::OPENROUTER_BASE_URL,
        model:    AppConfig::OPENROUTER_MODEL
      }.freeze
    }.freeze

    ALL         = CONFIG.keys.freeze
    SPEECH_ONLY = [ AZURE ].freeze
    DEFAULT     = CONFIG.key?(AppConfig::AI_DEFAULT_PROVIDER) ? AppConfig::AI_DEFAULT_PROVIDER : DEEPSEEK
  end

  module Pricing
    DEFAULT_CURRENCY           = "usd".freeze
    DECIMAL_PRECISION          = 6
    PER_MILLION                = 1_000_000
    DEFAULT_CACHE_DISCOUNT_RATIO = 0.5
    PRICING_REGISTRY_URL       = AppConfig::AI_PRICING_REGISTRY_URL
    SYNC_OPEN_TIMEOUT          = 5
    SYNC_READ_TIMEOUT          = 10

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
    RETRYING   = "retrying".freeze
    COMPLETED  = "completed".freeze
    FAILED     = "failed".freeze

    ALL            = [ QUEUED, PROCESSING, RETRYING, COMPLETED, FAILED ].freeze
    PROCESSING_SET = [ QUEUED, PROCESSING, RETRYING ].freeze
  end

  module RunFeature
    CHAT       = "chat".freeze
    SUMMARIZE  = "summarize".freeze
    TRANSLATE  = "translate".freeze
    ANALYZE    = "analyze".freeze
    TRANSCRIBE = "transcribe".freeze

    ALL = [ CHAT, SUMMARIZE, TRANSLATE, ANALYZE, TRANSCRIBE ].freeze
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
end
