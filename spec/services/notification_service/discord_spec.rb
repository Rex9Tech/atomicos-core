# frozen_string_literal: true

require "rails_helper"

RSpec.describe NotificationService::Discord do
  describe ".post_embed" do
    it "returns true without making HTTP calls when DISCORD_WEBHOOK_URL is blank" do
      stub_const("AppConfig::DISCORD_WEBHOOK_URL", nil)
      expect(Net::HTTP).not_to receive(:new)

      expect(
        described_class.post_embed(
          title: "Test Alert",
          description: "No webhook configured"
        )
      ).to be(true)
    end

    it "posts a red embed payload to Discord when DISCORD_WEBHOOK_URL is configured" do
      stub_const("AppConfig::DISCORD_WEBHOOK_URL", "https://discord.com/api/webhooks/123/abc")

      http_double = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).with("discord.com", 443).and_return(http_double)
      allow(http_double).to receive(:use_ssl=).with(true)
      allow(http_double).to receive(:open_timeout=).with(5)
      allow(http_double).to receive(:read_timeout=).with(10)

      captured_body = nil
      response_ok = Net::HTTPNoContent.new("1.1", "204", "No Content")
      allow(http_double).to receive(:request) do |req|
        captured_body = JSON.parse(req.body)
        response_ok
      end

      ok = described_class.post_embed(
        title: "Recording upload failure",
        description: "HTTP 503",
        url: "https://atomicos.io/admin/recordings/rec-1",
        fields: [
          { name: "User", value: "member@example.com", inline: true },
          { name: "Stage", value: "upload", inline: true }
        ]
      )

      expect(ok).to be(true)
      embed = captured_body.fetch("embeds").first
      expect(embed["color"]).to eq(described_class::DEFAULT_COLOR)
      expect(embed["title"]).to eq("Recording upload failure")
      expect(embed["url"]).to eq("https://atomicos.io/admin/recordings/rec-1")
      expect(embed["fields"].size).to eq(2)
    end

    it "returns false when Discord responds with an HTTP error" do
      stub_const("AppConfig::DISCORD_WEBHOOK_URL", "https://discord.com/api/webhooks/123/abc")

      http_double = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).and_return(http_double)
      allow(http_double).to receive(:use_ssl=)
      allow(http_double).to receive(:open_timeout=)
      allow(http_double).to receive(:read_timeout=)

      response_err = Net::HTTPBadRequest.new("1.1", "400", "Bad Request")
      allow(response_err).to receive(:body).and_return("invalid payload")
      allow(http_double).to receive(:request).and_return(response_err)

      expect(
        described_class.post_embed(title: "Alert", description: "Failed")
      ).to be(false)
    end
  end
end

RSpec.describe NotificationService::Center do
  describe ".recording_failure_alert" do
    let(:user) { create(:user) }
    let!(:super_admin) { create(:user, :super_admin) }
    let(:atom) do
      user.atoms.create!(
        title: "Live meeting",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::PROCESSING
      )
    end
    let(:recording) do
      Recording.create!(
        user: user,
        atom: atom,
        title: "Live meeting",
        status: RecordingConstants::Status::COMPLETED
      )
    end

    around do |example|
      original_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original_cache
    end

    it "alerts super admins without sending email and queues a red Discord webhook embed" do
      stub_const("AppConfig::DISCORD_WEBHOOK_URL", "https://discord.com/api/webhooks/123/abc")

      expect do
        described_class.recording_failure_alert(
          user: user,
          stage: "upload",
          reason: "HTTP 503",
          atom: atom,
          recording: recording,
          status_code: 503,
          file_size_bytes: 512.kilobytes
        )
      end.to have_enqueued_job(Notification::DeliverJob).with(
        channel: :discord,
        payload: hash_including(
          title: include(user.email),
          url: include("/admin/atoms/#{atom.id}"),
          fields: array_including(
            hash_including(name: "User", value: user.email, inline: true),
            hash_including(name: "Stage", value: "upload", inline: true)
          )
        )
      )

      email_jobs = ActiveJob::Base.queue_adapter.enqueued_jobs.select do |job|
        job[:job] == Notification::DeliverJob &&
          job[:args].first&.dig("channel") == "email"
      end
      expect(email_jobs).to be_empty
    end
  end
end
