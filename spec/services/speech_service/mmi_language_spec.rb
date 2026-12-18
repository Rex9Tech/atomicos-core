# frozen_string_literal: true

require "rails_helper"

RSpec.describe SpeechService::MmiLanguage do
  describe ".normalize_bcp47" do
    it "normalizes short codes to canonical BCP-47 tags" do
      expect(described_class.normalize_bcp47("my")).to eq("my-MM")
      expect(described_class.normalize_bcp47("MY-mm")).to eq("my-MM")
      expect(described_class.normalize_bcp47("en")).to eq("en-US")
      expect(described_class.normalize_bcp47("en-us")).to eq("en-US")
      expect(described_class.normalize_bcp47("zh-CN")).to eq("zh-CN")
      expect(described_class.normalize_bcp47("  ")).to be_nil
    end
  end

  describe ".default_for_locale" do
    it "maps Burmese UI locale to my-MM and all others to en-US" do
      expect(described_class.default_for_locale("my")).to eq("my-MM")
      expect(described_class.default_for_locale("my-MM")).to eq("my-MM")
      expect(described_class.default_for_locale("en")).to eq("en-US")
      expect(described_class.default_for_locale(nil)).to eq("en-US")
    end
  end

  describe ".language_codes_for" do
    it "returns bilingual MMI code pairs instead of single-language isolation" do
      expect(described_class.language_codes_for("my-MM")).to eq(%w[my-MM en-US])
      expect(described_class.language_codes_for("en-US")).to eq(%w[en-US my-MM])
      expect(described_class.language_codes_for(nil)).to eq(%w[en-US my-MM])
      expect(described_class.language_codes_for("ja-JP")).to eq(%w[ja-JP en-US])
    end
  end

  describe ".language_hint_sentence" do
    it "never produces an empty language sentence and enforces Myanmar Unicode anti-romanization rules" do
      [ "my-MM", "en-US", nil, "th-TH" ].each do |lang|
        sentence = described_class.language_hint_sentence(lang)
        expect(sentence).to be_present
        expect(sentence).not_to include("The audio language is .")
      end

      expect(described_class.language_hint_sentence("my-MM")).to include("Myanmar Unicode", "never Latin romanization")
      expect(described_class.language_hint_sentence("en-US")).to include("Myanmar Unicode", "never Latin romanization")
    end
  end

  describe ".vocabulary_for" do
    it "includes core terms plus the user's kept Spaces and Contacts" do
      user = create(:user)
      user.categories.create!(name: "Hysan Junior")
      user.contacts.create!(display_name: "U Aung Kyaw", email: "aungkyaw@example.com")

      vocab = described_class.vocabulary_for(user)

      expect(vocab).to include("AtomicOS", "latest version", "Hysan Junior", "U Aung Kyaw")
      expect(vocab.size).to be <= 80
    end
  end
end
