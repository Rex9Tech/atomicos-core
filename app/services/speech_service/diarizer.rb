# app/services/speech_service/diarizer.rb
#
# Speaker diarization for live meeting transcription.
#
# The Gemini Live API transcribes audio but cannot label voices (its
# inputAudioTranscription has no diarization option), so live sessions run a
# short-window diarization pass over recent audio with the Gemini
# Audio-understanding diarization returns TOON tabular segments:
#
#   ```toon
#   segments[2]{speaker,start,end,text}:
#     Rex,0.0,2.4,"..."
#     Blazing Fox,2.4,4.8,"..."
#   ```
#
# Windows are small (<= 90s) so a pass costs ~2-6s - the labels catch up a few
# seconds behind the live captions. Burmese and other languages are supported
# because the model transcribes and diarizes in one pass.
require "net/http"
require "json"
require "base64"

module SpeechService
  class Diarizer
    LOG_PREFIX = "[Diarizer]".freeze
    READ_TIMEOUT_SECONDS = 45
    OPEN_TIMEOUT_SECONDS = 20
    # One retry per model on transient provider failures (503/429).
    RETRY_DELAY_SECONDS = 2

    INSTRUCTION = <<~TXT.freeze
      You are a meeting transcription engine. Transcribe the audio VERBATIM.
      Identify each distinct speaker by voice. If speakers address each other
      by name or nickname (e.g. Rex, Alex, Bro, Dawg), use that name (adding a
      number like Bro 1, Bro 2 only when two different voices share the same
      nickname).
      Otherwise, NEVER label speakers "Unknown 1", "Unknown 2", "Speaker 1",
      "Person 1", or "Participant 1". Invent a distinct, playful
      Adjective + Animal name (e.g. Blazing Fox, Silent Owl) for each unnamed
      voice and keep that name consistent for the same voice throughout.
      Return ONLY TOON format inside a ```toon block (never JSON):
      ```toon
      segments[2]{speaker,start,end,text}:
        Rex,0.0,2.4,"Morning team."
        Blazing Fox,2.4,5.1,"Ready to review."
      ```
      Rules:
      - N in segments[N] must be the exact row count;
      - one row per continuous speaker turn; escape quotes inside text as \\";
      - start/end are seconds from the beginning of the audio you are given;
      - keep the spoken language unchanged (do not translate);
      - never summarize, never add commentary, never invent words;
      - do NOT split one voice into multiple speakers due to pauses, laughter, volume, or tone shifts; only assign a second speaker when a genuinely distinct human voice is heard.

      #{SpeechConstants::Mmi::TRANSCRIPTION_RULES}
    TXT

    # Returns an array of hashes:
    #   [{ speaker: "Blazing Fox", text: "...", start_s: 0.0, end_s: 2.4 }, ...]
    # nil when every model fails or the payload cannot be parsed.
    #
    # `samples` is an ordered list of known voices ({ label:, pcm: }) that is
    # prepended to the audio as short reference samples (see build_prompt).
    def self.diarize(pcm:, language: nil, samples: [], known_speakers: [])
      new.diarize(pcm: pcm, language: language, samples: samples, known_speakers: known_speakers)
    end

    # Post-finish diarization of a whole recording. The audio is normalized to
    # PCM16@16k, walked in chunks, and every chunk is diarized with the voices
    # seen so far (plus preloaded owner/contact voice profiles) as reference
    # samples, keeping speaker names consistent end to end.
    def self.diarize_full_audio(bytes:, language: nil, known_speakers: [], reference_samples: [])
      new.diarize_full_audio(
        bytes: bytes,
        language: language,
        known_speakers: known_speakers,
        reference_samples: reference_samples
      )
    end

    # Streams 5-minute PCM slices directly from an audio file on disk so
    # multi-hour recordings never exhaust worker RAM.
    # Returns { segments:, model:, usage:, audio_seconds: } or nil when failed.
    def self.diarize_audio_file(path:, language: nil, known_speakers: [], reference_samples: [])
      diarizer = new
      segments = diarizer.diarize_audio_file_segments(
        path: path,
        language: language,
        known_speakers: known_speakers,
        reference_samples: reference_samples
      )
      return nil if segments.blank?

      {
        segments: segments,
        model: diarizer.usage[:model],
        usage: diarizer.usage[:metadata],
        audio_seconds: diarizer.usage[:audio_seconds]
      }
    end

    attr_reader :usage

    def initialize
      primary = AppConfig::GEMINI_DIARIZATION_MODEL.to_s.strip
      fallback = AppConfig::GEMINI_DIARIZATION_FALLBACK_MODEL.to_s.strip
      @models = [ primary, fallback, "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite" ]
        .reject(&:blank?).uniq.first(3)
      reset_usage!
    end

    def diarize(pcm:, language: nil, samples: [], known_speakers: [])
      return nil if pcm.blank?
      return nil if AppConfig::GEMINI_API_KEY.blank?

      prefix = samples.filter_map { |sample| sample[:pcm] }.join
      wav = wrap_wav(prefix + pcm)
      prompt = build_prompt(language, samples, known_speakers: known_speakers)

      @models.each do |model|
        segments = call_model(model, wav, prompt)
        return segments if segments
      end

      nil
    end

    # --- Full-recording mode --------------------------------------------------

    AUDIO_BYTES_PER_SECOND = 32_000
    FULL_AUDIO_CHUNK_SECONDS = 300
    MAX_SPEAKERS = 6
    SAMPLE_SECONDS = 3
    PHANTOM_MAX_DURATION_SECONDS = 1.5
    PHANTOM_MAX_WORDS = 3

    def diarize_full_audio(bytes:, language: nil, known_speakers: [], reference_samples: [])
      pcm = normalize_to_pcm16(bytes)
      return nil if pcm.blank?

      samples = normalize_reference_samples(reference_samples)
      segments = []
      offset = 0.0

      each_chunk(pcm) do |chunk|
        status = process_chunk_pcm(
          chunk: chunk,
          samples: samples,
          language: language,
          known_speakers: known_speakers,
          offset: offset,
          segments: segments
        )
        return consolidate_phantom_speakers(segments).presence if status == :stop_with_partial
        return nil if status == :abort

        offset += chunk.bytesize / AUDIO_BYTES_PER_SECOND.to_f
      end

      consolidate_phantom_speakers(segments).presence
    end

    def diarize_audio_file(path:, language: nil, known_speakers: [], reference_samples: [])
      segments = diarize_audio_file_segments(
        path: path,
        language: language,
        known_speakers: known_speakers,
        reference_samples: reference_samples
      )
      return nil if segments.blank?

      {
        segments: segments,
        model: @usage[:model],
        usage: @usage[:metadata],
        audio_seconds: @usage[:audio_seconds]
      }
    end

    def diarize_audio_file_segments(path:, language: nil, known_speakers: [], reference_samples: [])
      return nil if path.blank? || !File.exist?(path) || File.zero?(path)

      reset_usage!
      total_seconds = probe_duration_seconds(path)
      @usage[:audio_seconds] = total_seconds.to_f if total_seconds&.positive?
      samples = normalize_reference_samples(reference_samples)
      segments = []
      offset = 0.0

      loop do
        break if total_seconds&.positive? && offset >= total_seconds

        chunk = extract_pcm_slice(path, offset, FULL_AUDIO_CHUNK_SECONDS)
        if chunk.blank? && offset.zero?
          fallback_pcm = strip_wav_header(File.binread(path))
          return diarize_pcm_chunks(
            pcm: fallback_pcm,
            samples: samples,
            language: language,
            known_speakers: known_speakers
          ) if fallback_pcm.present?

          return nil
        end
        break if chunk.blank?

        status = process_chunk_pcm(
          chunk: chunk,
          samples: samples,
          language: language,
          known_speakers: known_speakers,
          offset: offset,
          segments: segments
        )
        return consolidate_phantom_speakers(segments).presence if status == :stop_with_partial
        return nil if status == :abort

        chunk_seconds = chunk.bytesize / AUDIO_BYTES_PER_SECOND.to_f
        break if chunk_seconds <= 0.0

        offset += chunk_seconds
      end

      @usage[:audio_seconds] = offset if @usage[:audio_seconds].to_f <= 0 && offset.positive?
      consolidate_phantom_speakers(segments).presence
    end

    def consolidate_phantom_speakers(segments)
      list = Array(segments)
      return list if list.length < 2

      unique_speakers = list.map { |seg| seg[:speaker].to_s }.uniq(&:downcase)
      return list if unique_speakers.length < 3

      by_speaker = list.each_with_index.group_by { |seg, _idx| seg[:speaker].to_s.downcase }
      phantom_keys = by_speaker.filter_map do |key, entries|
        sample_label = entries.first.first[:speaker]
        next unless SpeechService::SpeakerNamer.placeholder?(sample_label)
        next if entries.length > 1

        seg = entries.first.first
        duration = seg[:end_s].to_f - seg[:start_s].to_f
        words = seg[:text].to_s.split(/\s+/).length
        key if duration < PHANTOM_MAX_DURATION_SECONDS && words <= PHANTOM_MAX_WORDS
      end
      return list if phantom_keys.empty?

      phantom_set = phantom_keys.to_set
      list.each_with_index.map do |seg, idx|
        next seg unless phantom_set.include?(seg[:speaker].to_s.downcase)

        neighbor = find_non_phantom_neighbor(list, idx, phantom_set)
        neighbor ? seg.merge(speaker: neighbor[:speaker]) : seg
      end
    end

    private

    def find_non_phantom_neighbor(list, idx, phantom_set)
      (idx - 1).downto(0) do |left|
        return list[left] unless phantom_set.include?(list[left][:speaker].to_s.downcase)
      end
      (idx + 1).upto(list.length - 1) do |right|
        return list[right] unless phantom_set.include?(list[right][:speaker].to_s.downcase)
      end
      nil
    end

    def normalize_reference_samples(reference_samples)
      Array(reference_samples).filter_map do |sample|
        next unless sample.is_a?(Hash)

        label = sample[:label].to_s.strip
        pcm = sample[:pcm].to_s.b
        next if label.blank? || pcm.bytesize < AUDIO_BYTES_PER_SECOND / 2

        { label: label, pcm: pcm }
      end.uniq { |item| item[:label].downcase }.first([ MAX_SPEAKERS - 1, 1 ].max)
    end

    def build_prompt(language, samples, known_speakers: [])
      prompt = INSTRUCTION.dup
      prompt << "\n#{SpeechService::MmiLanguage.language_hint_sentence(language)}"

      cleaned_speakers = Array(known_speakers).filter_map { |name| name.to_s.strip.presence }.uniq
      if cleaned_speakers.any?
        prompt << "\nKnown participants: #{cleaned_speakers.join(', ')}. Prefer these exact participant names over nicknames or Animal labels whenever a voice matches by tone or is addressed by that name."
      end

      unless samples.blank?
        list = samples.each_with_index.map { |sample, index| "#{index + 1}: #{sample[:label]}" }.join(", ")
        prompt << "\n\n" << <<~CONTEXT
          The clip begins with #{samples.length} reference voice samples in this order - #{list}. DO NOT transcribe the reference samples.
          Compare vocal tone, pitch, and timbre in the meeting against those reference clips: label every matching turn with that exact reference speaker name.
          Only pick a new Adjective + Animal name (or real heard name) not in the reference list for a voice that matches none of the reference samples.
        CONTEXT
      end

      prompt
    end

    # --- full-recording mode helpers -----------------------------------------

    def diarize_pcm_chunks(pcm:, samples:, language:, known_speakers:)
      segments = []
      offset = 0.0

      each_chunk(pcm) do |chunk|
        status = process_chunk_pcm(
          chunk: chunk,
          samples: samples,
          language: language,
          known_speakers: known_speakers,
          offset: offset,
          segments: segments
        )
        return consolidate_phantom_speakers(segments).presence if status == :stop_with_partial
        return nil if status == :abort

        offset += chunk.bytesize / AUDIO_BYTES_PER_SECOND.to_f
      end

      consolidate_phantom_speakers(segments).presence
    end

    def process_chunk_pcm(chunk:, samples:, language:, known_speakers:, offset:, segments:)
      prefix = samples.sum { |sample| sample[:pcm].bytesize } / AUDIO_BYTES_PER_SECOND.to_f
      result = diarize(
        pcm: chunk,
        language: language,
        samples: samples,
        known_speakers: known_speakers
      )
      if result.blank?
        return offset.positive? ? :stop_with_partial : :abort
      end

      new_labels = {}
      result.each do |segment|
        text = segment[:text].to_s.strip
        next if text.empty?
        next if segment[:end_s].to_f <= prefix + 0.3 # reference-sample leak

        label, is_new = speaker_label_for(segment[:speaker], samples, new_labels)
        capture_speaker_sample(label, samples, chunk, segment[:start_s], segment[:end_s]) if is_new

        start_s = [ segment[:start_s].to_f - prefix, 0.0 ].max
        end_s = [ segment[:end_s].to_f - prefix, start_s + 0.2 ].max
        segments << {
          speaker: label,
          text: text,
          start_s: (offset + start_s).round(2),
          end_s: (offset + end_s).round(2)
        }
      end

      :ok
    end

    def probe_duration_seconds(path)
      require "open3"

      stdout, _stderr, status = Open3.capture3(
        "ffprobe", "-v", "error",
        "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1:nokey=1",
        path.to_s
      )
      return nil unless status.success?

      duration = stdout.to_s.strip.to_f
      duration.positive? ? duration : nil
    rescue StandardError => e
      Rails.logger.warn("#{LOG_PREFIX} duration probe failed: #{e.message}")
      nil
    end

    def extract_pcm_slice(path, offset_seconds, duration_seconds)
      require "open3"

      stdout, _stderr, status = Open3.capture3(
        "ffmpeg", "-v", "error",
        "-ss", format("%.2f", offset_seconds),
        "-t", duration_seconds.to_s,
        "-i", path.to_s,
        "-ac", "1", "-ar", "16000", "-f", "s16le", "pipe:1",
        binmode: true
      )
      return nil unless status.success?

      pcm = stdout.to_s.b
      pcm.presence
    rescue StandardError => e
      Rails.logger.warn("#{LOG_PREFIX} slice extraction failed at #{offset_seconds}s: #{e.message}")
      nil
    end

    def each_chunk(pcm)
      chunk_bytes = FULL_AUDIO_CHUNK_SECONDS * AUDIO_BYTES_PER_SECOND
      offset = 0
      while offset < pcm.bytesize
        yield pcm.byteslice(offset, chunk_bytes)
        offset += chunk_bytes
      end
    end

    # Whatever the client uploaded (WAV, m4a, ...) becomes raw PCM16@16k -
    # ffmpeg when it can, a WAV header strip when it cannot.
    def normalize_to_pcm16(bytes)
      raw = bytes.to_s.b
      return nil if raw.blank?

      require "open3"
      require "tempfile"

      input = Tempfile.new([ "atomicos_diar_in", ".audio" ])
      output = Tempfile.new([ "atomicos_diar_out", ".pcm" ])
      input.binmode
      input.write(raw)
      input.flush

      _stdout, _stderr, status = Open3.capture3(
        "ffmpeg", "-v", "error", "-y", "-i", input.path,
        "-ac", "1", "-ar", "16000", "-f", "s16le", output.path
      )
      output.binmode
      pcm = status.success? ? output.read : nil
      return pcm.to_s.b if pcm.present?

      strip_wav_header(raw)
    rescue => e
      Rails.logger.warn("#{LOG_PREFIX} normalize failed: #{e.message}")
      strip_wav_header(raw)
    ensure
      input&.close!
      output&.close!
    end

    def strip_wav_header(raw)
      return nil unless raw.bytesize > 44 && raw[0, 4] == "RIFF" && raw[8, 4] == "WAVE"

      raw.byteslice(44, raw.bytesize - 44)
    end

    def speaker_label_for(model_speaker, samples, new_labels)
      raw = model_speaker.to_s.strip
      unless SpeechService::SpeakerNamer.generic?(raw)
        existing = samples.find { |sample| sample[:label].casecmp?(raw) }
        return [ existing[:label], false ] if existing

        return [ raw, true ]
      end

      index = raw[/\d+/]&.to_i

      if index && index >= 1 && index <= samples.length
        [ samples[index - 1][:label], false ]
      elsif index && new_labels.key?(index)
        [ new_labels[index], true ]
      else
        label = SpeechService::SpeakerNamer.for_index(samples.length + 1)
        new_labels[index] = label if index
        [ label, true ]
      end
    end

    def capture_speaker_sample(label, samples, chunk, start_s, end_s)
      return if samples.length >= MAX_SPEAKERS
      return if samples.any? { |sample| sample[:label].casecmp?(label) }

      from = (start_s.to_f * AUDIO_BYTES_PER_SECOND).round
      length = [
        ((end_s.to_f - start_s.to_f) * AUDIO_BYTES_PER_SECOND),
        SAMPLE_SECONDS * AUDIO_BYTES_PER_SECOND
      ].min.round
      return if from.negative? || length < AUDIO_BYTES_PER_SECOND / 2

      sample = chunk.byteslice(from, length)
      return if sample.nil? || sample.bytesize < AUDIO_BYTES_PER_SECOND / 2

      samples << { label: label, pcm: sample }
    end

    def reset_usage!
      @usage = {
        model: nil,
        audio_seconds: 0.0,
        metadata: {
          AiConstants::UsageKeys::PROMPT_TOKEN_COUNT => 0,
          AiConstants::UsageKeys::CANDIDATES_TOKEN_COUNT => 0,
          AiConstants::UsageKeys::THOUGHTS_TOKEN_COUNT => 0,
          AiConstants::UsageKeys::CACHED_CONTENT_TOKEN_COUNT_CAMEL => 0,
          AiConstants::UsageKeys::TOTAL_TOKEN_COUNT => 0
        }
      }
    end

    def record_usage!(model, body)
      data = parse_json(body)
      return if data.nil?

      @usage[:model] ||= model
      meta = data["usageMetadata"]
      return unless meta.is_a?(Hash)

      @usage[:metadata].each_key do |key|
        @usage[:metadata][key] += meta[key].to_i
      end
    end

    def call_model(model, wav, prompt)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      2.times do |attempt|
        response = post_generate(model, wav, prompt)
        code = response.code.to_i

        if code == 200
          segments = parse_segments(extract_text(response.body))
          if segments
            record_usage!(model, response.body)
            ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
            Rails.logger.info("#{LOG_PREFIX} #{model}: #{segments.length} segments in #{ms}ms")
            return segments
          end

          Rails.logger.warn("#{LOG_PREFIX} #{model}: unparseable body #{response.body.to_s[0, 200]}")
          return nil
        end

        body = parse_json(response.body)
        message = body&.dig("error", "message").to_s[0, 200]
        Rails.logger.warn("#{LOG_PREFIX} #{model} HTTP #{code} (attempt #{attempt + 1}): #{message}")

        # Definitive 4xx (bad request) will not improve with a retry.
        return nil if code >= 400 && code < 500 && code != 429

        sleep RETRY_DELAY_SECONDS if attempt.zero?
      end
      nil
    rescue => e
      Rails.logger.error("#{LOG_PREFIX} #{model} error: #{e.class}: #{e.message}")
      nil
    end

    def post_generate(model, wav, prompt)
      payload = {
        "contents" => [ {
          "role" => "user",
          "parts" => [
            { "text" => prompt },
            { "inline_data" => { "mime_type" => "audio/wav", "data" => Base64.strict_encode64(wav) } }
          ]
        } ],
        "generationConfig" => {
          "temperature" => 0
        }
      }

      uri = URI("#{AppConfig::GEMINI_BASE_URL}/v1beta/models/#{model}:generateContent?key=#{AppConfig::GEMINI_API_KEY}")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = OPEN_TIMEOUT_SECONDS
      http.read_timeout = READ_TIMEOUT_SECONDS
      http.post(uri.request_uri, payload.to_json, "Content-Type" => "application/json")
    end

    def extract_text(body)
      data = parse_json(body)
      return "" if data.nil?

      parts = data.dig("candidates", 0, "content", "parts")
      return "" unless parts.is_a?(Array)

      parts.filter_map { |part| part["text"] }.join
    end

    # Decodes TOON segment tables via Ai::ToonService (tolerating fenced ```toon
    # or conversational wrappers) with a JSON-shape fallback if needed.
    def parse_segments(text)
      raw = text.to_s.strip
      return nil if raw.empty?

      data = decode_payload(raw)
      return nil unless data.is_a?(Hash)

      list = data["segments"]
      return nil unless list.is_a?(Array)

      segments = list.each_with_index.filter_map do |entry, idx|
        next unless entry.is_a?(Hash)

        raw_speaker = entry["speaker"].to_s.strip
        text = entry["text"].to_s.strip
        next if text.empty?

        fallback_idx = raw_speaker[/\d+/]&.to_i || (idx + 1)
        speaker = SpeechService::SpeakerNamer.resolve(raw_speaker, fallback_index: fallback_idx)

        {
          speaker: speaker,
          text: text,
          start_s: to_seconds(entry["start"]),
          end_s: to_seconds(entry["end"])
        }
      end

      segments.empty? ? nil : segments
    end

    # The model can answer with numbers, "12.5", or "01:23".
    def to_seconds(value)
      case value
      when Numeric then value.to_f
      when String
        if value.include?(":")
          parts = value.split(":").map(&:to_f)
          parts.reverse.each_with_index.sum { |part, index| part * (60**index) }
        else
          value.to_f
        end
      else 0.0
      end
    end

    def decode_payload(raw)
      converted = Ai::ToonService.toon_to_json(raw).to_s.strip
      unwrapped = converted.sub(/\A```(?:json)?\s*/i, "").sub(/\s*```\z/, "")
      start = unwrapped.index("{")
      finish = unwrapped.rindex("}")
      return parse_json(unwrapped[start..finish]) if start && finish

      toon_match = raw.match(/```toon\s*(.*?)\s*```/mi)
      decoded = Ai::ToonService.decode(toon_match ? toon_match[1] : raw)
      return decoded if decoded.is_a?(Hash)

      nil
    end

    def parse_json(value)
      JSON.parse(value.to_s)
    rescue JSON::ParserError
      nil
    end

    # Minimal 16 kHz mono PCM16 WAV container for the Gemini audio part.
    def wrap_wav(pcm)
      bytes = pcm.to_s.b
      [
        "RIFF", bytes.bytesize + 36, "WAVE", "fmt ", 16, 1, 1, 16_000,
        32_000, 2, 16, "data", bytes.bytesize
      ].pack("a4Va4a4VvvVVvva4V") + bytes
    end
  end
end
