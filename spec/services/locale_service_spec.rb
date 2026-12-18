# frozen_string_literal: true

require "rails_helper"

RSpec.describe LocaleService do
  describe ".extract" do
    it "extracts supported primary language tags from locale or Accept-Language values" do
      expect(described_class.extract("my")).to eq("my")
      expect(described_class.extract("my-MM")).to eq("my")
      expect(described_class.extract("my_MM")).to eq("my")
      expect(described_class.extract("en-US;q=0.9")).to eq("en")
      expect(described_class.extract("fr-FR")).to be_nil
      expect(described_class.extract("  ")).to be_nil
    end
  end

  describe ".normalize" do
    it "normalizes supported locales and falls back cleanly" do
      expect(described_class.normalize("my-MM")).to eq("my")
      expect(described_class.normalize("en_US")).to eq("en")
      expect(described_class.normalize("fr-FR")).to eq("en")
    end

    it "respects active I18n.locale when input is blank" do
      I18n.with_locale(:my) do
        expect(described_class.normalize(nil)).to eq("my")
      end
    end
  end

  describe ".language_name" do
    it "maps locales cleanly to human-readable LLM language labels" do
      expect(described_class.language_name("my")).to eq("Burmese (Myanmar language)")
      expect(described_class.language_name("my-MM")).to eq("Burmese (Myanmar language)")
      expect(described_class.language_name("en")).to eq("English")
      expect(described_class.language_name("fr-FR")).to eq("English")
    end
  end
end
