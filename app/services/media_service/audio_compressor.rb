# app/services/media_service/audio_compressor.rb

require "open3"

module MediaService
  class AudioCompressor
    LOG_PREFIX = "[AudioCompressor]".freeze

    # Compresses an audio file and returns the output path.
    # @param input_path [String] path to the source audio file
    # @param output_path [String] optional path for the compressed output
    # @return [String] path to the compressed file
    # @raise [MediaService::Error] if FFmpeg fails
    def self.compress(input_path, output_path: nil)
      new(input_path, output_path: output_path).compress
    end

    def initialize(input_path, output_path: nil)
      @input_path = input_path
      @output_path = output_path || generate_output_path(input_path)
    end

    def compress
      validate_input!
      run_ffmpeg!
      validate_output!
      @output_path
    end

    private

    def validate_input!
      raise Error, "Input file not found: #{@input_path}" unless File.exist?(@input_path)
      raise Error, "Input file is empty: #{@input_path}" if File.zero?(@input_path)
    end

    def validate_output!
      raise Error, "Output file not created: #{@output_path}" unless File.exist?(@output_path)
      raise Error, "Output file is empty: #{@output_path}" if File.zero?(@output_path)
    end

    def run_ffmpeg!
      cmd = build_ffmpeg_command
      Rails.logger.info("#{LOG_PREFIX} Running: #{cmd.join(' ')}")

      _stdout, stderr, status = Open3.capture3(*cmd)

      unless status.success?
        Rails.logger.error("#{LOG_PREFIX} FFmpeg failed (exit #{status.exitstatus}): #{stderr.last(500)}")
        raise Error, "FFmpeg exited with status #{status.exitstatus}: #{stderr.last(200)}"
      end

      Rails.logger.info("#{LOG_PREFIX} Compression complete: #{File.size(@input_path)} -> #{File.size(@output_path)} bytes")
    end

    def build_ffmpeg_command
      channels, sample_rate, bitrate = voice_safe_encoding_profile
      cmd = [
        "ffmpeg",
        "-i", @input_path,
        "-vn",
        "-acodec", audio_codec,
        "-b:a", bitrate,
        "-ar", sample_rate.to_s,
        "-ac", channels.to_s
      ]
      cmd += [ "-movflags", "+faststart" ] if m4a_output?
      cmd + [ "-y", @output_path ]
    end

    def voice_safe_encoding_profile
      stream_info = probe_audio_stream
      src_channels = stream_info[:channels]
      src_rate = stream_info[:sample_rate]

      # Mono low-rate voice recordings (e.g. 16 kHz meeting audio) should never
      # be upsampled to 44.1 kHz stereo 128k, which wastes storage and upload time.
      if src_channels == 1 && src_rate&.positive? && src_rate <= 24_000
        return [ 1, src_rate, "48k" ]
      end

      channels = src_channels&.positive? ? [ src_channels, 2 ].min : 2
      sample_rate = src_rate&.positive? ? [ src_rate, 44_100 ].min : 44_100
      [ channels, sample_rate, MediaConstants.audio_bitrate ]
    end

    def probe_audio_stream
      stdout, _stderr, status = Open3.capture3(
        "ffprobe", "-v", "error",
        "-select_streams", "a:0",
        "-show_entries", "stream=channels,sample_rate",
        "-of", "csv=p=0",
        @input_path.to_s
      )
      return {} unless status.success?

      parts = stdout.to_s.strip.split(",")
      channels = parts[0].to_i if parts[0].present?
      sample_rate = parts[1].to_i if parts[1].present?
      { channels: channels, sample_rate: sample_rate }
    rescue StandardError
      {}
    end

    def audio_codec
      input_ext == MediaConstants::AUDIO_EXT_MP3 ? "libmp3lame" : MediaConstants.audio_codec
    end

    def input_ext
      File.extname(@input_path).delete(".").downcase
    end

    def m4a_output?
      File.extname(@output_path).delete(".").downcase == MediaConstants::AUDIO_EXT_M4A
    end

    def generate_output_path(input_path)
      dir = File.dirname(input_path)
      ext = File.extname(input_path)
      base = File.basename(input_path, ext)
      out_ext = if MediaConstants::AAC_INCOMPATIBLE_AUDIO_EXTENSIONS.include?(input_ext)
                  ".#{MediaConstants::AUDIO_EXT_M4A}"
      else
                  ext
      end
      File.join(dir, "#{base}_compressed#{out_ext}")
    end
  end
end
