# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Typed Metadata Contracts (Law U15)" do
  describe Atom::Metadata do
    it "validates valid fields and enforces array/hash/string shapes and rogue key rejection" do
      valid = described_class.from_h(
        "url" => "https://example.com/post",
        "content" => "Summary text",
        "stt_language" => "en",
        "timezone" => "Asia/Yangon",
        "reminders" => [ { "id" => "r1", "title" => "Follow up", "completed" => false } ],
        "suggested_speakers" => %w[Alice Bob],
        "server_stt_queued" => true,
        "diarization_queued" => false,
        "diarized" => true,
        "failure_reason" => "insufficient_credits"
      )
      expect(valid).to be_valid

      bad_reminders = described_class.from_h("reminders" => "not-an-array")
      expect(bad_reminders).not_to be_valid
      expect(bad_reminders.errors[:reminders]).to include("must be an array")

      bad_reminder_entry = described_class.from_h("reminders" => [ "string_entry" ])
      expect(bad_reminder_entry).not_to be_valid
      expect(bad_reminder_entry.errors[:reminders]).to include("entries must be objects")

      bad_speakers = described_class.from_h("suggested_speakers" => { "a" => 1 })
      expect(bad_speakers).not_to be_valid
      expect(bad_speakers.errors[:suggested_speakers]).to include("must be an array")

      bad_speaker_entry = described_class.from_h("suggested_speakers" => [ 123 ])
      expect(bad_speaker_entry).not_to be_valid
      expect(bad_speaker_entry.errors[:suggested_speakers]).to include("entries must be strings")

      rogue = described_class.from_h("unknown_key" => "x")
      expect(rogue).not_to be_valid
    end
  end

  describe Recording::Metadata do
    it "accepts known attributes and rejects unrecognized keys" do
      expect(described_class.from_h("client_platform" => "ios", "notes" => "Draft")).to be_valid
      expect(described_class.from_h("extra" => true)).not_to be_valid
    end
  end

  describe User::Preferences do
    it "provides defaults and enforces integer lead minutes between 1 and 1440" do
      defaults = described_class.new
      expect(defaults.alerts_enabled).to be(true)
      expect(defaults.alert_lead_minutes).to eq(30)
      expect(defaults).to be_valid

      expect(described_class.from_h("alert_lead_minutes" => nil)).to be_valid
      expect(described_class.from_h("alert_lead_minutes" => 0)).not_to be_valid
      expect(described_class.from_h("alert_lead_minutes" => 1441)).not_to be_valid
      expect(described_class.from_h("alerts_enabled" => false, "unknown_pref" => 1)).not_to be_valid
    end
  end

  describe Ai::Profile::Settings do
    it "casts float parameters and rejects rogue keys" do
      settings = described_class.from_h(
        "top_p" => "0.9",
        "presence_penalty" => "0.2",
        "frequency_penalty" => "0.1",
        "stop_sequences" => [ "END" ]
      )
      expect(settings).to be_valid
      expect(settings.top_p).to eq(0.9)
      expect(described_class.from_h("rogue" => 1)).not_to be_valid
    end
  end

  describe Ai::Run::Metadata do
    it "casts telemetry fields and rejects rogue keys" do
      meta = described_class.from_h(
        "endpoint" => "chat/completions",
        "cached_tokens" => "150",
        "audio_seconds" => "12.5",
        "chunk_index" => 1,
        "total_chunks" => 3
      )
      expect(meta).to be_valid
      expect(meta.cached_tokens).to eq(150)
      expect(described_class.from_h("bad_field" => 1)).not_to be_valid
    end
  end

  describe Client::Version::Metadata do
    it "validates min_os_version format and rejects rogue keys" do
      expect(described_class.from_h("release_notes" => "Bug fixes", "min_os_version" => "16.2")).to be_valid
      expect(described_class.from_h("min_os_version" => "v16-beta")).not_to be_valid
      expect(described_class.from_h("rogue" => true)).not_to be_valid
    end
  end

  describe CreditTransaction::Metadata do
    it "accepts typed billing fields and rejects rogue keys" do
      meta = described_class.from_h("provider" => "gemini", "cost_usd" => "0.05", "capped_to_balance" => true)
      expect(meta).to be_valid
      expect(meta.capped_to_balance).to be(true)
      expect(described_class.from_h("rogue" => 1)).not_to be_valid
    end
  end

  describe Feedback::Metadata do
    it "accepts feedback telemetry fields and rejects rogue keys" do
      expect(described_class.from_h("app_version" => "1.2.0", "locale" => "my-MM", "viewport" => "390x844")).to be_valid
      expect(described_class.from_h("rogue" => 1)).not_to be_valid
    end
  end

  describe Notification::Metadata do
    it "accepts template context fields and rejects rogue keys" do
      expect(described_class.from_h("source" => "admin_portal", "currency" => "USD", "amount" => "25.00")).to be_valid
      expect(described_class.from_h("rogue" => 1)).not_to be_valid
    end
  end

  describe UserNotification::Metadata do
    it "accepts inbox operation fields and rejects rogue keys" do
      expect(described_class.from_h("type" => "summary", "channel" => "socket", "size_bytes" => 512)).to be_valid
      expect(described_class.from_h("rogue" => 1)).not_to be_valid
    end
  end
end
