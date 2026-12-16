# AtomicOS Ecosystem Architecture & Product Guide

> Built on the **RexOne (`rex-9`)** cross-platform foundation (`LAW.md`, `AGENTS.md`, `ECOSYSTEM.md`).  
> This document gives both humans and AI agents a transparent, canonical map of every AtomicOS domain, subsystem, design rule, and deployment pipeline across all three repositories.

---

## 1. Repository Topology & Brand Identity

| Repo | Directory | Stack | Brand / Identifier |
| :--- | :--- | :--- | :--- |
| **Core API** | `atomicos-core` | Rails 8.1, PostgreSQL 18, Solid Queue / Cache / Cable, Garage S3 | `AtomicOS Core` (`atomicos.io`) |
| **Web App** | `atomicos-web` | React 19, TypeScript, Vite, Tailwind CSS v4 | `atomicos-web` (`https://atomicos.io`) |
| **Mobile App** | `atomicos-mobile` | Flutter, GetX, Drift (SQLite), Android & iOS | `atomicos_mobile` (`com.rex9.atomicos`, deep link `atomicos://`) |

Brand configuration lives in `atomicos-core/brand.config.json` and is applied across all three repositories exclusively through `./scripts/rebrand.sh`. Official brand assets (`logo.png`, `logo_light.png`, `logo_dark.png`) live in `atomicos-core/brand/`, `atomicos-web/public/brand/`, and `atomicos-mobile/assets/brand/`.

---

## 2. Core Domain Architecture (`atomicos-core`)

### A. Knowledge Workspace (`Atoms`, `Neurons / Categories`, `User Preferences`)
- **Atoms (`atoms` / `Atom`)**: Primary knowledge units sourced from notes, meetings, imported URLs, shares, or uploaded assets (`AtomConstants::Source::ALL`). Stores `summary_blocks`, `transcript_segments`, `note` (user-authored), `meeting_started_at`, `meeting_ended_at`, `keywords` (`string[]`, GIN), `entities` (`jsonb`, GIN), `search_vector` (`tsvector` + GIN + `atoms_search_vector_update` trigger), `metadata` (`Atom::Metadata`, including device `timezone`, compact AI-generated `smart_notes` kept strictly separate from `note`, and multi-slot `reminders` array), and polymorphic `assets`. Newly extracted reminders in `metadata["reminders"]` start as `"proposed"` (`AtomConstants::ReminderStatus::PROPOSED`) and only schedule `Atoms::SendReminderPushJob` push notifications after confirmation via `PUT /v1/atoms/:id/reminders/confirm` or `PUT /v1/atoms/:id/reminders/:reminder_id`.
- **Neurons (`categories` / `Category`)**: User-scoped personal taxonomy grouping atoms and AI chat rooms (`category_id`).
- **Native-First Calendar & Smart Reminders (`users.preferences`, `DeviceCalendarService`)**: Calendar sync runs natively on-device via iOS EventKit / Android `CalendarContract` (`DeviceCalendarService`) across iCloud, Google, Outlook, and Exchange with zero server OAuth tokens or duplicate calendar tables. Server-side AI reminders honor per-user preferences in `users.preferences` (`User::Preferences`: `alerts_enabled`, `alert_lead_minutes`, managed at `GET/PUT /v1/settings/preferences`).
- **IAM & Superadmin Consoles (`/admin`)**: Standard non-admin users (`IamConstants::Role::USER`) hold full CRUD permissions (`IamConstants::DefaultPermissions::USER`) across `atoms`, `categories`, `recordings`, `speech`, `chat_rooms`, `chat_messages`, and `assets`. Superadmins (`super_admin?` only) have Administrate consoles at `/admin/atoms`, `/admin/categories`, `/admin/recordings`, `/admin/recording/transcripts`, `/admin/app_settings`, and `/admin/credit_transactions`, alongside `/admin/red`, `/admin/pulse`, `/admin/queue`, `/admin/cache`, `/admin/cable`, and OpenAPI `/admin/api-docs` (`swagger/v1/swagger.yaml`). Admin portal settings live at `GET/PUT /v1/admin/settings` (`V1::Admin::SettingsController`).

### B. Long-Meeting Recording & Unified Always-Array Transcript Streaming (`1h–8h+`)
- **Session Lifecycle**: `POST /v1/recordings` creates a `Recording`, `PATCH /v1/recordings/:id` updates duration/status, `POST /v1/recordings/:id/segments` registers uploaded 5-minute audio segments (`audio_segments`) so long meetings stream audio progressively via Garage presigned uploads and merge cleanly in `Atoms::AssembleRecordingSegmentsJob`, `POST /v1/recordings/:id/finish` finalizes into an `Atom` and queues `Recordings::SummarizeAtomJob` on the `ai` (Waka) queue, and `POST /v1/recordings/:id/reprocess` retries summary generation if needed.
- **Unified Always-Array Ingest (`recording_transcripts` / `Recording::Transcript`)**:
  - `POST /v1/recordings/:id/transcripts` accepts ordered transcript slices (`sequence_index`, `segments`, `text`, `started_at_secs`, `ended_at_secs`) and always returns an array (`[row]` for short meetings, `[row0, row1, ...]` when split).
  - `Recording::TranscriptService.append!` is idempotent per `(recording_id, sequence_index)` and automatically splits oversized batches by `ai.meeting_transcript_max_chars` (default `8000`) and `ai.meeting_transcript_max_segments` (default `100`).
  - Non-streaming `finish` payloads are also split via `store_full!` into `Recording::Transcript` rows, eliminating truncation caps and Solid Queue payload bloat.
- **Instant Voice-to-Knowledge Pipeline**: Every screen with an AI input (`AiPage`, `AtomDetailsPage`) supports Telegram-style neumorphic voice dictation inside `AppAskComposer` (empty input shows a Mic button, non-empty swaps to Send plus an inline append Mic with a 120s per-tap safety cap and 12s silence auto-stop) alongside Option 2 Global Voice Command (long-press the Home AI Brain FAB or pick `Voice Command` from the speed dial for auto-executed navigation or smart AI-profile routing after 3s silence or saying `"Atom go"`).
- **Spaces as Pure UI Folders**: Chat rooms organize under Spaces or General visually while `Ai::MemoryRetriever` searches the entire workspace unconditionally (`scope: workspace`) with full access across General and all Spaces.
- **Worker Isolation, Full Doc/PDF OCR & Resumable Map-Reduce**: CPU-heavy audio diarization, FFmpeg voice extraction, and document/image ingestion run on the `:media` Solid Queue worker (`queue_as :media`), freeing the Fiber `:ai` worker for low-latency chat and voice commands. `DocumentExtractionService` supports up to 120,000 characters across PDF, DOCX, XLSX, PPTX, RTF, and text, falling back to `Ai::DocumentOcrService` (Gemini multimodal vision) for scanned PDFs and uploaded images, while `Ai::RunService#summarize_map_reduce` caches chunk outputs in `atom.metadata.summary_chunks` so retries resume mid-run instead of re-billing completed chunks.

### C. AI System, Cost Tracking & Map-Reduce Summarization
- **RexOne AI Engine**: Uses `Ai::Profile` (`Ai::Profile::Settings`), `Ai::Run` (`Ai::Run::Metadata`), `Ai::Price` (`ai_prices`), `Ai::CostCalculator`, `Ai::PriceSyncService`, `Ai::SyncModelPricesJob`, and `Ai::Providers::{Client,Base,DeepSeek,Gemini,OpenAi,Anthropic,OpenRouter}`.
- **Zero-Truncation Hierarchical Map-Reduce (`Ai::RunService.execute_summarize`)**:
  - Transcripts under `ai.summary_chunk_max_chars` (default `12000`) run in a single pass.
  - Longer transcripts (`1h–8h+`) split cleanly on paragraph/sentence/whitespace boundaries, summarize each section with `AiConstants::AiPrompt::SUMMARIZE_CHUNK` (logging every `Ai::Run` with `chunk_index` & `total_chunks` in `metadata` for complete analytics and token cost tracking), and synthesize into one cohesive final summary (`AiConstants::AiPrompt::SUMMARIZE_MARKDOWN`).
- **Intelligent Device-Locale Summarization & Speaker Naming**:
  - Client `X-Locale` / `Accept-Language` drives `summary_language_for(locale)` (`en` and `my`) so headings, explanations, and bullet points are written in the user's preferred language (e.g., Burmese for `my` even for English meetings; English for `en` even for Chinese/Burmese meetings) while preserving key technical terms, proper nouns, numbers, and original-language phrases for record accuracy.
  - `SpeechService::SpeakerNamer` prioritizes contextual names/nicknames (`Rex`, `Bro 1`, `Bro 2`) and falls back to friendly `Adjective + Animal` identifiers (`Blazing Fox`, `Burning Tiger`, `Little Rabbit`, …) instead of `Speaker 1/2`.
- **Keyword/Entity Memory Recall & TOON Serialization (`Ai::MemoryRetriever`)**:
  - Queries `atoms.search_vector` (`'simple'` full-text search), `atoms.keywords`, `atoms.entities`, `ILIKE`, and `recording_transcripts.text`, serializing recalled notes/meetings strictly with `Ai::ToonService.encode` inside ```` ```toon ```` blocks before sending context to Chat AI.

### D. Billing & Credits
- **Single Unified Decimal Credits (`credit_transactions`, `CreditTransaction::Metadata`, `CreditsService`, `AppSetting`)**: Stores `decimal(14,4)` balances directly on `users.credits`, `payment_products.credits`, and `credit_transactions` (`$0.20 = 6 credits`, `$1 = 30 credits`, `$25/mo = 480 credits`, `$240/yr = 5,760 credits`). Meeting charges combine real AI token USD cost and transcription duration, while AI chat charges purely by input/output tokens. Every ledger entry captures `cost_usd`, tokens, and `audio_seconds` inside `CreditTransaction::Metadata` for admin transparency (`GET /v1/admin/payment/credits/summary`).
- **Payment Providers (`Payment::Providers::Client`)**:
  - **Stripe** (primary web checkout & subscriptions), **Google Play**, and **Apple App Store** (mobile IAP).
  - **MyanMyanPay (`Payment::Providers::Myanmyanpay`)**: Structured under `Payment::Providers::Base` with `SignatureVerificationError`, `verify_webhook`, `supported_webhook_event?`, `get_session`, `Webhooks::MyanmyanpayController`, and `myanmyanpay_enabled` / `available_on_myanmyanpay` toggles. *(See `TODO(myanmyanpay)` markers in `app/services/payment/providers/myanmyanpay.rb` before enabling live MMQR merchant keys.)*

---

## 3. Configurable Upload & Meeting Limits (`ENV`)

All size and chunking limits live in `atomicos-core/config/app_config.rb` and `.env.example`:

| Runtime Setting Key (`Admin > Settings`) | Default | Purpose |
| :--- | :--- | :--- |
| `media.max_video_size_mb` | `300` | Max video upload size |
| `media.max_audio_size_mb` | `100` | Max audio upload size |
| `media.max_image_size_mb` | `10` | Max image upload size |
| `media.max_other_size_mb` | `30` | Max document/other upload size |
| `ai.meeting_transcript_max_chars` | `8000` | Max chars per stored `Recording::Transcript` slice |
| `ai.meeting_transcript_max_segments` | `100` | Max segments per stored `Recording::Transcript` slice |
| `ai.summary_chunk_max_chars` | `12000` | Threshold/chunk size for map-reduce summarization |
| `speech.live_idle_timeout_seconds` | `30` | Idle close timeout for live STT WebSockets |
| `speech.live_max_session_seconds` | `480` | Max session duration before seamless upstream STT socket rotation |
| `speech.live_diarization_buffer_seconds` | `300` | Audio buffer horizon retained for live diarization |
| `speech.live_diarization_window_seconds` | `60` | Diarization sliding window length |
| `speech.live_diarization_min_seconds` | `8` | Minimum new speech duration before diarization pass |

---

## 4. Design System & Neumorphism Rules

- **Strict Token Discipline**: Neither `atomicos-web` (`src/design/`) nor `atomicos-mobile` (`lib/design/`) may hardcode raw colors, spacing, typography, or bypass shared date/time helpers (`npm run check:architecture` enforces web rules).
- **AtomicOS Neumorphism (`atomicos-mobile`)**:
  - Neutral surfaces use `AppNeumoSurface` (`ENeumoDepth.raised` / `ENeumoDepth.inset`) with opaque `colors.neumo` clay and dual shadows (`colors.neumoShadow` / `colors.neumoInsetShadow`).
  - **Neumorphic Green Primary & Tinted Clay**: Primary green actions and badges must never render as flat solid fills or muddy translucent washes over shadows. Use `colors.neumoPrimaryGradient()`, `colors.neumoPrimaryShadow` / `colors.neumoPrimaryShadowSoft` / `colors.neumoPrimaryInsetShadow` for primary green surfaces (e.g., `AppButton` primary, `HomeSpeedDial` FAB, unread `NotificationBell` badge, pressed neon buttons) and opaque `colors.neumoTinted` for soft accent pills (e.g., credits chip and badges).

---

## 5. Branching (`dev` → `uat` → `main`) & Release Pipelines

All three repositories maintain `dev`, `uat`, and `main` branches:
- **Core (`atomicos-core`)**: CI/CD via `.github/workflows/ci-cd.yml`; production runs via `docker-compose.yaml` (`prod-atomicos-*` containers).
- **Web (`atomicos-web`)**: CI/CD via `.github/workflows/ci-cd.yml`; deployable via `docker-compose.yaml`, `vercel.json`, and `./scripts/uat.sh` / `./scripts/prod.sh`.
- **Mobile (`atomicos-mobile`)**:
  - **Android Play Store**: `.github/workflows/build_android.yaml` triggers automatically on push to `main` (production) or `uat` (internal track), or manually via `workflow_dispatch`; local helper `./scripts/release_android.sh`.
  - **iOS TestFlight / App Store**: Run `./scripts/release_ios.sh` (or `./scripts/preflight_check.sh` first) to build, sign, and upload to TestFlight automatically using your local App Store Connect / fastlane / Xcode credentials.
