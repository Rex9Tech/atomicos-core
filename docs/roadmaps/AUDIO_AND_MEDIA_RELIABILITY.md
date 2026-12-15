# Audio, Upload & Document Reliability Roadmap (Phases 1-3)

> **Repositories:** `atomicos-core`, `atomicos-mobile`, `atomicos-web`
> **Goal:** Zero data loss on multi-hour recordings, large file uploads, and document/video ingestion, with immediate user and Super Admin visibility on any terminal failure.

---

## Phase 1: Immediate Protection (Shipped)

1. **Multi-Hour Server Diarization (`atomicos-core`)**
   - Removed the silent 90-minute cap (`FULL_AUDIO_MAX_SECONDS`) in `SpeechService::Diarizer`.
   - Added disk-streaming 5-minute PCM slice extraction (`SpeechService::Diarizer.diarize_audio_file`, `SpeechService::VoiceSampleService.extract_from_audio_file`) and streaming S3/HTTP download (`Atoms::DiarizeTranscriptJob#download_to_file`, `Atoms::ProcessAssetContentJob#diarize_audio`) so 2+ hour meetings never buffer whole raw audio in Waka worker RAM.
   - Updated `SpeechService::GeminiSpeech` to keep segmented WAV slices on disk, read one chunk at a time, and preserve partial chunk results instead of discarding an entire long meeting when one slice is blank.
   - Updated `MediaService::AudioCompressor` so mono voice (`<= 24 kHz`) encodes at mono 48 kbps instead of upsampling to 44.1 kHz stereo 128 kbps, and deferred `Media::CompressMediaJob` while `atom.metadata.diarization_queued` is active.

2. **On-Device Audio Compression & Crash Safety (`atomicos-mobile`)**
   - Added native iOS (`AVAssetReader` + `AVAssetWriter` in `AppDelegate.swift`) and Android (`MediaCodec` AAC + `MediaMuxer` in `AudioCompressor.kt`) WAV-to-M4A 32 kbps mono compression via `AudioCompressionService`, reducing a 200 MB 1h 44m WAV to ~25 MB before upload (well under Cloudflare's 100 MB proxy cap), including auto-compression when retrying older failed WAV entries.
   - Moved active recording capture from `getTemporaryDirectory()` (purgeable by iOS under disk pressure) to `ApplicationSupport/active_recordings/`.
   - Added 15-second local recording checkpoints, crashed WAV header repair (`SpeechService.repairWavHeaderIfNeeded`), retry-safe `_finalizedAudioPath` preservation across `/finish` retries, and an offline `pendingRecordings` queue so starting/finishing a meeting offline never drops audio or transcripts.

3. **Zero Silent Failures (`atomicos-core` + `atomicos-mobile`)**
   - Added `POST /v1/recordings/:id/upload-failed` and `NotificationService::Center.recording_failure_alert` so terminal client upload failures (HTTP 413/422), job retry exhaustions (`DiarizeTranscriptJob`, `SummarizeAtomJob`, `ProcessAssetContentJob`), and empty stuck recordings alert both the owner and all Super Admins, and immediately summarize any transcripts already saved in `recording_transcripts`.

---

## Phase 2: Streaming Chunked Recording & Direct-to-S3 Multipart Uploads

### 2.1 Progressive 5-Minute Segmented Recording + Live Transcript Flushing
Instead of holding one monolithic audio file locally until the end of a 2-hour meeting:
- **Segment Rotation (`atomicos-mobile`)**: Rotate capture files every 5 minutes (keeping an atomic overlap or seamless ring buffer while closing and encoding the finished 5-minute WAV to ~1.2 MB M4A).
- **In-Meeting Background Upload**: Enqueue each completed 5-minute segment for upload while the meeting is still running (`sequence_index = 0, 1, 2...`).
- **Incremental Transcript Sync**: Periodically flush newly committed transcript text and segments to `POST /v1/recordings/:id/transcripts` every 30-60 seconds during live meetings so Postgres always holds a near-real-time transcript backup.
- **Expected Result**: When a user taps Stop after a 2-hour meeting, 95%+ of the audio segments and transcripts are already persisted on the server.

### 2.2 Direct-to-Garage S3 Presigned Multipart Upload (`atomicos-core` + `Mobile` + `Web`)
Currently all file uploads (`POST /v1/assets/upload`) stream through Cloudflare (100 MB proxy request limit) and Puma threads before reaching Garage (`put_object`).
- **Core API Endpoints**:
  - `POST /v1/assets/uploads/init`: Validates permissions, extension, declared byte size (`MEDIA_MAX_VIDEO_SIZE_MB` = 300 MB, `MEDIA_MAX_AUDIO_SIZE_MB` = 500 MB), creates a `pending` `Asset` + `upload_id` via `Aws::S3::Client#create_multipart_upload` in `StorageService::Garage`, and returns presigned `upload_part` URLs for 5-10 MB parts (or a single presigned `put_object` URL for files <= 10 MB).
  - `POST /v1/assets/uploads/:id/parts`: Signs additional part URLs on demand for resumed uploads.
  - `POST /v1/assets/uploads/:id/complete`: Calls `complete_multipart_upload` with `{ part_number, etag }[]`, verifies object existence via `head_object`, transitions the asset, and triggers background media/atom processing jobs.
  - `DELETE /v1/assets/uploads/:id`: Aborts unfinished multipart uploads and cleans up orphan parts via `abort_multipart_upload`.
- **Upload Transport**: Mobile (`MediaUploadService`) and Web upload chunks directly to the Garage S3 public endpoint with CORS enabled, bypassing Cloudflare's 100 MB proxy cap and freeing Puma API threads.

### 2.3 Worker Isolation (FFmpeg Off the Fiber Pool)
- Split FFmpeg audio transcoding, PCM slice extraction, and chunked Gemini audio preprocessing off the cooperative Fiber `:ai` worker (`config/queue.yml`) onto the OS-thread `:media` worker (`config/queue.media.yml`) or a dedicated preprocessing step so CPU-bound FFmpeg runs never block concurrent AI LLM HTTP fibers.

---

## Phase 3: Document OCR, Full-Text Map-Reduce, Video STT & Cost Resilience

### 3.1 Document Extraction Expansion & Scanned PDF OCR
- **Remove Silent 12,000-Character Truncation**: `DocumentExtractionService` currently hard-caps `READ_BYTES = 400_000` and `MAX_CHARS = 12_000` (~3-4 pages). Raise extraction bounds, extract full text across pages, and summarize large documents through `Ai::RunService.execute_summarize` (`summarize_map_reduce`) while recording a clear truncation notice in `atom.metadata` if an extreme file still exceeds model budgets.
- **Scanned PDFs & Images**: When `pdftotext` returns blank/near-empty text on a PDF, render pages (or send PDF/image directly within inline/Files API caps) to Gemini multimodal vision/OCR inside `Atoms::ProcessAssetContentJob` instead of marking the atom `COMPLETED` with zero summary.
- **Office Formats**: Add clean extractors (or explicit unsupported-format warnings) for `.xlsx`, `.pptx`, `.doc`, `.rtf`, and archive containers so user-selected files from `FileType.any` never silently become empty atoms.

### 3.2 Uploaded Video Audio-Track Transcription
- Extend `Atoms::ProcessAssetContentJob::PROCESSABLE_FORMATS` to extract audio tracks from uploaded `video` assets (`mp4`, `mov`, `webm`, `mkv`) via `ffmpeg -vn -ac 1 -ar 16000 -b:a 32k` on the `:media` queue, then run the Phase 1 streaming diarizer + summary pipeline so uploaded lecture/meeting videos produce full multi-speaker transcripts and summaries.

### 3.3 Resumable Map-Reduce Summarization
- Persist intermediate section summaries (`chunk_index -> partial_summary`) inside `atom.metadata` or a child table during `Ai::RunService#summarize_map_reduce`. If chunk 4 of 6 hits a transient provider 503 error, job retries resume from chunk 4 instead of re-billing chunks 1-3.
