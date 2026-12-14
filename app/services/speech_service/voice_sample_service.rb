# frozen_string_literal: true

require "base64"
require "open3"
require "tempfile"

# app/services/speech_service/voice_sample_service.rb
# Compresses short 1-3.5s reference voice clips to base64 MP3 (32kbps mono)
# for persistent User / Contact voice recognition, and decodes them back to
# PCM16@16kHz mono for SpeechService::Diarizer reference sample preloading.
module SpeechService
  class VoiceSampleService
    LOG_PREFIX         = "[VoiceSampleService]".freeze
    SAMPLE_RATE        = 16_000
    BYTES_PER_SECOND   = SAMPLE_RATE * 2
    MAX_SAMPLE_SECONDS = 3.5
    MIN_SAMPLE_SECONDS = 1.0
    BITRATE            = "32k".freeze

    class << self
      def encode_pcm(pcm_bytes)
        raw = pcm_bytes.to_s.b
        max_bytes = (MAX_SAMPLE_SECONDS * BYTES_PER_SECOND).round
        min_bytes = (MIN_SAMPLE_SECONDS * BYTES_PER_SECOND).round
        return nil if raw.bytesize < min_bytes

        clipped = raw.byteslice(0, [ raw.bytesize, max_bytes ].min)

        input = Tempfile.new([ "voice_in", ".pcm" ])
        output = Tempfile.new([ "voice_out", ".mp3" ])
        input.binmode
        input.write(clipped)
        input.flush

        _stdout, _stderr, status = Open3.capture3(
          "ffmpeg", "-v", "error", "-y",
          "-f", "s16le", "-ar", SAMPLE_RATE.to_s, "-ac", "1",
          "-i", input.path,
          "-b:a", BITRATE, "-f", "mp3", output.path
        )
        return nil unless status.success?

        output.binmode
        mp3 = output.read
        mp3.present? ? Base64.strict_encode64(mp3) : nil
      rescue StandardError => e
        Rails.logger.warn("#{LOG_PREFIX} encode_pcm failed: #{e.message}")
        nil
      ensure
        input&.close!
        output&.close!
      end

      def decode_to_pcm(base64_str)
        clean = base64_str.to_s.strip
        return nil if clean.blank?

        mp3_bytes = Base64.decode64(clean)
        return nil if mp3_bytes.blank?

        input = Tempfile.new([ "voice_in", ".mp3" ])
        output = Tempfile.new([ "voice_out", ".pcm" ])
        input.binmode
        input.write(mp3_bytes)
        input.flush

        _stdout, _stderr, status = Open3.capture3(
          "ffmpeg", "-v", "error", "-y",
          "-i", input.path,
          "-ac", "1", "-ar", SAMPLE_RATE.to_s, "-f", "s16le", output.path
        )
        return nil unless status.success?

        output.binmode
        pcm = output.read.to_s.b
        pcm.presence
      rescue StandardError => e
        Rails.logger.warn("#{LOG_PREFIX} decode_to_pcm failed: #{e.message}")
        nil
      ensure
        input&.close!
        output&.close!
      end

      def extract_from_audio_file(path:, segments:, speaker:)
        target = speaker.to_s.strip
        return nil if path.blank? || !File.exist?(path) || target.blank?

        chosen = best_segment_for(segments, target)
        return nil if chosen.nil?

        start_s = [ chosen[:start_s].to_f, 0.0 ].max
        duration_s = [ chosen[:duration_s].to_f, MAX_SAMPLE_SECONDS ].min
        return nil if duration_s < MIN_SAMPLE_SECONDS

        output = Tempfile.new([ "voice_clip", ".mp3" ])
        _stdout, _stderr, status = Open3.capture3(
          "ffmpeg", "-v", "error", "-y",
          "-ss", format("%.2f", start_s),
          "-t", format("%.2f", duration_s),
          "-i", path.to_s,
          "-ac", "1", "-ar", SAMPLE_RATE.to_s, "-b:a", BITRATE, "-f", "mp3", output.path
        )
        return nil unless status.success?

        output.binmode
        mp3 = output.read
        mp3.present? ? Base64.strict_encode64(mp3) : nil
      rescue StandardError => e
        Rails.logger.warn("#{LOG_PREFIX} extract_from_audio_file failed: #{e.message}")
        nil
      ensure
        output&.close!
      end

      def extract_from_audio_bytes(bytes:, segments:, speaker:)
        raw = bytes.to_s.b
        return nil if raw.blank? || speaker.to_s.strip.blank?

        input = Tempfile.new([ "voice_src", ".audio" ])
        input.binmode
        input.write(raw)
        input.flush

        extract_from_audio_file(path: input.path, segments: segments, speaker: speaker)
      rescue StandardError => e
        Rails.logger.warn("#{LOG_PREFIX} extract_from_audio_bytes failed: #{e.message}")
        nil
      ensure
        input&.close!
      end

      private

      def best_segment_for(segments, target)
        matching = Array(segments).filter_map do |seg|
          next unless seg.is_a?(Hash)

          seg_speaker = (seg[:speaker] || seg["speaker"]).to_s.strip
          next unless seg_speaker.casecmp?(target)

          start_s = (seg[:start_s] || seg["start"]).to_f
          end_s = (seg[:end_s] || seg["end"]).to_f
          duration_s = end_s - start_s
          next if duration_s < MIN_SAMPLE_SECONDS

          { start_s: start_s, duration_s: duration_s }
        end
        return nil if matching.empty?

        ideal = matching.select { |item| item[:duration_s].between?(2.0, 4.5) }
        return ideal.max_by { |item| item[:duration_s] } if ideal.any?

        matching.max_by { |item| item[:duration_s] }
      end
    end
  end
end
