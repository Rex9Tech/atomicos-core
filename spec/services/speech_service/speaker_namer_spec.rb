# frozen_string_literal: true

require "rails_helper"

RSpec.describe SpeechService::SpeakerNamer do
  describe ".for_index" do
    it "maps 1-based speaker indexes across Adj + Animal combinations and suffixes cycles cleanly" do
      adjectives = SpeechConstants::Speaker::ADJECTIVES
      animals = SpeechConstants::Speaker::ANIMALS
      total = adjectives.length * animals.length

      expect(described_class.for_index(1)).to eq("#{adjectives[0]} #{animals[0]}")
      expect(described_class.for_index(2)).to eq("#{adjectives[1]} #{animals[1]}")
      expect(described_class.for_index(3)).to eq("#{adjectives[2]} #{animals[2]}")

      first_cycle = (1..total).map { |i| described_class.for_index(i) }
      expect(first_cycle.uniq.length).to eq(total)

      expect(described_class.for_index(total + 1)).to eq("#{described_class.for_index(1)} 2")
      expect(described_class.for_index(0)).to eq(described_class.for_index(1))
    end
  end

  describe ".generic?" do
    it "treats blank and generic Speaker N / Unknown labels as generic" do
      expect(described_class.generic?("")).to be(true)
      expect(described_class.generic?("Speaker 1")).to be(true)
      expect(described_class.generic?("speaker2")).to be(true)
      expect(described_class.generic?("Unknown")).to be(true)
      expect(described_class.generic?("Participant 3")).to be(true)
    end

    it "keeps real names, nicknames, and animal names non-generic" do
      expect(described_class.generic?("Rex")).to be(false)
      expect(described_class.generic?("Bro 1")).to be(false)
      expect(described_class.generic?("Blazing Fox")).to be(false)
    end
  end

  describe ".resolve" do
    it "replaces generic labels with Adj + Animal fallback and preserves contextual names" do
      expect(described_class.resolve("Speaker 2", fallback_index: 2)).to eq(described_class.for_index(2))
      expect(described_class.resolve(nil, fallback_index: 3)).to eq(described_class.for_index(3))
      expect(described_class.resolve("Bro 1", fallback_index: 1)).to eq("Bro 1")
    end
  end

  describe ".placeholder?" do
    it "detects generic and Adjective + Animal placeholder labels while preserving real person names" do
      expect(described_class.placeholder?("Speaker 1")).to be(true)
      expect(described_class.placeholder?("Blazing Fox")).to be(true)
      expect(described_class.placeholder?("blazing fox 2")).to be(true)
      expect(described_class.placeholder?("Rex")).to be(false)
      expect(described_class.placeholder?("Kyaw Kyaw")).to be(false)
    end
  end
end
