# frozen_string_literal: true

# app/services/recording/transcript_service.rb
# Manages recording transcript storage using one unified always-array contract
# (`[row]` for short meetings, `[row0, row1, ...]` for long multi-hour meetings).
class Recording::TranscriptService
  class << self
    # Appends live or batched transcript data to a recording, automatically
    # splitting oversized payloads into consecutive ordered Recording::Transcript
    # rows so meetings of any duration never lose data or hit payload limits.
    def append!(recording:, sequence_index:, segments: [], text: nil, started_at_secs: nil, ended_at_secs: nil)
      base_index = sequence_index.to_i
      normalized_segments = normalize_segments(segments)
      clean_text = text.to_s.strip

      slices = build_slices(
        normalized_segments: normalized_segments,
        clean_text: clean_text,
        started_at_secs: started_at_secs,
        ended_at_secs: ended_at_secs
      )
      return [] if slices.empty?

      slices.each_with_index.map do |slice, offset|
        upsert_transcript!(
          recording: recording,
          atom: recording.atom,
          sequence_index: base_index + offset,
          segments: slice[:segments],
          text: slice[:text],
          started_at_secs: slice[:started_at_secs] || started_at_secs,
          ended_at_secs: slice[:ended_at_secs] || ended_at_secs
        )
      end
    end

    # Stores a finished recording's full transcript/segments using the same
    # always-array split rules when streaming transcripts were not pre-sent.
    def store_full!(recording:, atom:, segments: [], text: nil)
      normalized_segments = normalize_segments(segments)
      clean_text = text.to_s.strip
      slices = build_slices(
        normalized_segments: normalized_segments,
        clean_text: clean_text,
        started_at_secs: nil,
        ended_at_secs: nil
      )
      return [] if slices.empty?

      slices.each_with_index.map do |slice, index|
        upsert_transcript!(
          recording: recording,
          atom: atom,
          sequence_index: index,
          segments: slice[:segments],
          text: slice[:text],
          started_at_secs: slice[:started_at_secs],
          ended_at_secs: slice[:ended_at_secs]
        )
      end
    end

    def attach_to_atom!(recording:, atom:)
      return 0 if recording.nil? || atom.nil?

      recording.transcripts.where(atom_id: nil).update_all(atom_id: atom.id, updated_at: Time.current)
    end

    def full_text_for(record)
      return "" if record.nil?

      record.transcripts.ordered.filter_map { |row| row.text.presence }.join("\n\n")
    end

    def all_segments_for(record)
      return [] if record.nil?

      record.transcripts.ordered.flat_map { |row| Array(row.segments) }
    end

    def normalize_segments(segments)
      Array(segments).filter_map do |segment|
        next unless segment.respond_to?(:[])

        text = (segment[:text] || segment["text"]).to_s.strip
        next if text.empty?

        speaker = SpeechService::SpeakerNamer.resolve(
          segment[:speaker] || segment["speaker"],
          fallback_index: 1
        )
        start_val = segment[:start] || segment["start"]
        end_val = segment[:end] || segment["end"]
        {
          "speaker" => speaker,
          "text" => text,
          "start" => start_val.to_f.round(2),
          "end" => end_val.to_f.round(2)
        }
      end
    end

    private

    def build_slices(normalized_segments:, clean_text:, started_at_secs:, ended_at_secs:)
      if normalized_segments.any?
        slice_segments(normalized_segments)
      elsif clean_text.present?
        slice_text(clean_text).map do |part|
          {
            segments: [],
            text: part,
            started_at_secs: started_at_secs,
            ended_at_secs: ended_at_secs
          }
        end
      else
        []
      end
    end

    def upsert_transcript!(recording:, atom:, sequence_index:, segments:, text:, started_at_secs:, ended_at_secs:)
      resolved_text = text.to_s.strip
      if resolved_text.empty? && segments.any?
        resolved_text = segments.filter_map { |seg| seg["text"].presence }.join("\n\n")
      end

      transcript = Recording::Transcript.find_or_initialize_by(
        recording_id: recording.id,
        sequence_index: sequence_index
      )
      transcript.assign_attributes(
        atom_id: atom&.id || transcript.atom_id,
        segments: segments,
        text: resolved_text,
        char_count: resolved_text.length,
        started_at_secs: started_at_secs,
        ended_at_secs: ended_at_secs
      )
      transcript.save!
      transcript
    end

    def slice_segments(segments)
      max_chars = [ SettingService.get(SettingConstants::Keys::AI_MEETING_TRANSCRIPT_MAX_CHARS).to_i, 100 ].max
      max_segments = [ SettingService.get(SettingConstants::Keys::AI_MEETING_TRANSCRIPT_MAX_SEGMENTS).to_i, 1 ].max

      slices = []
      current_segments = []
      current_chars = 0

      segments.each do |segment|
        seg_len = segment["text"].length + 2
        would_exceed_count = current_segments.size >= max_segments
        would_exceed_chars = current_segments.any? && (current_chars + seg_len > max_chars)

        if would_exceed_count || would_exceed_chars
          slices << build_segment_slice(current_segments)
          current_segments = []
          current_chars = 0
        end

        current_segments << segment
        current_chars += seg_len
      end

      slices << build_segment_slice(current_segments) if current_segments.any?
      slices
    end

    def build_segment_slice(segments)
      {
        segments: segments,
        text: segments.filter_map { |seg| seg["text"].presence }.join("\n\n"),
        started_at_secs: segments.first&.dig("start"),
        ended_at_secs: segments.last&.dig("end")
      }
    end

    def slice_text(text)
      max_chars = [ SettingService.get(SettingConstants::Keys::AI_MEETING_TRANSCRIPT_MAX_CHARS).to_i, 100 ].max
      return [ text ] if text.length <= max_chars

      parts = []
      remaining = text.dup

      until remaining.empty?
        if remaining.length <= max_chars
          parts << remaining.strip
          break
        end

        slice = remaining[0, max_chars]
        split_at = slice.rindex("\n\n") || slice.rindex(/\n/) || slice.rindex(/[.!?]\s/) || slice.rindex(/\s/)
        split_at = max_chars if split_at.nil? || split_at < (max_chars / 2)

        part = remaining[0, split_at].strip
        parts << part if part.present?
        remaining = remaining[split_at..].to_s.strip
      end

      parts
    end
  end
end
