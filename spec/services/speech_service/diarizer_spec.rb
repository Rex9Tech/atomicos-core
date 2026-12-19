# frozen_string_literal: true

require "rails_helper"

RSpec.describe SpeechService::Diarizer do
  describe ".parse_segments" do
    it "decodes TOON segments, resolves generic labels via SpeakerNamer, and preserves contextual names" do
      payload = <<~TOON
        ```toon
        segments[3]{speaker,start,end,text}:
          Speaker 1,0.0,1.5,"Morning everyone."
          Unknown 2,1.6,2.4,"Hey Rex!"
          Bro 1,2.5,3.5,"Let's start."
        ```
      TOON

      segments = described_class.allocate.send(:parse_segments, payload)

      expect(segments.map { |s| s[:speaker] }).to eq([
        SpeechService::SpeakerNamer.for_index(1),
        SpeechService::SpeakerNamer.for_index(2),
        "Bro 1"
      ])
      expect(segments.map { |s| s[:text] }).to eq([ "Morning everyone.", "Hey Rex!", "Let's start." ])
      expect(segments.map { |s| s[:start_s] }).to eq([ 0.0, 1.6, 2.5 ])
    end

    it "instructs Gemini in TOON with Adj + Animal speaker defaults instead of Unknown 1 / JSON" do
      expect(described_class::INSTRUCTION).to include("Adjective + Animal")
      expect(described_class::INSTRUCTION).not_to include("Breezy Koala")
      expect(described_class::INSTRUCTION).to include("```toon")
      expect(described_class::INSTRUCTION).not_to include("otherwise label them Unknown 1")
      expect(described_class::INSTRUCTION).not_to include("Return ONLY JSON")
      expect(described_class::INSTRUCTION).to include("standard Myanmar Unicode script")
    end

    it "builds MMI language hints without empty blank placeholders" do
      diarizer = described_class.new
      blank_lang_prompt = diarizer.send(:build_prompt, nil, [])
      burmese_prompt = diarizer.send(:build_prompt, "my-MM", [])

      expect(blank_lang_prompt).not_to include("The audio language is .")
      expect(burmese_prompt).to include("Burmese (my-MM)", "never Latin romanization")
    end
  end

  describe "#consolidate_phantom_speakers and preloaded reference samples" do
    it "collapses brief single-turn phantom placeholder speakers into adjacent real speakers" do
      diarizer = described_class.new
      segments = [
        { speaker: "Rex", text: "Let's review the roadmap.", start_s: 0.0, end_s: 4.0 },
        { speaker: "Swift Falcon", text: "Yeah.", start_s: 4.1, end_s: 4.7 },
        { speaker: "Guts", text: "Sounds good to me.", start_s: 5.0, end_s: 7.5 }
      ]

      cleaned = diarizer.consolidate_phantom_speakers(segments)
      expect(cleaned.map { |s| s[:speaker] }).to eq([ "Rex", "Rex", "Guts" ])
    end

    it "preloads reference voice samples ahead of the first chunk" do
      diarizer = described_class.new
      pcm = "\x01\x00".b * 32_000 # 2s PCM
      ref_pcm = "\x02\x00".b * 16_000 # 1s ref sample

      allow(diarizer).to receive(:normalize_to_pcm16).and_return(pcm)
      received_samples = nil
      allow(diarizer).to receive(:diarize) do |args|
        received_samples = args[:samples]
        [ { speaker: "Rex", text: "Hello team", start_s: 1.2, end_s: 2.8 } ]
      end

      segments = diarizer.diarize_full_audio(
        bytes: "WAV",
        reference_samples: [ { label: "Rex", pcm: ref_pcm } ]
      )

      expect(received_samples.map { |s| s[:label] }).to eq([ "Rex" ])
      expect(segments.first[:speaker]).to eq("Rex")
      expect(segments.first[:start_s]).to be >= 0.0
    end

    it "streams multi-hour recordings beyond 90 minutes without dropping them" do
      diarizer = described_class.new
      Tempfile.create([ "long_meeting", ".m4a" ]) do |file|
        file.binmode
        file.write("M4ADATA")
        file.flush

        chunk_pcm = "\x01\x00".b * (described_class::FULL_AUDIO_CHUNK_SECONDS * described_class::AUDIO_BYTES_PER_SECOND / 2)
        offsets = []
        allow(diarizer).to receive(:probe_duration_seconds).with(file.path).and_return(6274.0)
        allow(diarizer).to receive(:extract_pcm_slice) do |_path, offset, _duration|
          offsets << offset
          offset < 6274.0 ? chunk_pcm : nil
        end
        allow(diarizer).to receive(:diarize) do |args|
          [ { speaker: "Rex", text: "Continuing discussion", start_s: args[:samples].sum { |s| s[:pcm].bytesize } / 32_000.0 + 1.0, end_s: 12.0 } ]
        end

        result = diarizer.diarize_audio_file(path: file.path, language: "en")
        expect(offsets.length).to be > 18 # > 90 minutes (18 x 300s)
        expect(result).not_to be_nil
        expect(result[:segments].last[:start_s]).to be > 5400.0
        expect(result[:audio_seconds]).to eq(6274.0)
      end
    end
  end
end
