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
    end
  end
end
