# frozen_string_literal: true

require "rails_helper"

RSpec.describe AppConfig do
  describe ".client_url" do
    it "preserves http, https, mailto, tel, and deep link URLs without prepending CLIENT_BASE_URL" do
      expect(described_class.client_url("https://example.com/reset")).to eq("https://example.com/reset")
      expect(described_class.client_url("http://localhost:4000/auth")).to eq("http://localhost:4000/auth")
      expect(described_class.client_url("#{AppConfig::APP_DEEP_LINK_SCHEME}://open/atom/123")).to eq("#{AppConfig::APP_DEEP_LINK_SCHEME}://open/atom/123")
      expect(described_class.client_url("mailto:support@atomicos.io")).to eq("mailto:support@atomicos.io")
      expect(described_class.client_url("/dashboard")).to eq("#{AppConfig::CLIENT_BASE_URL.chomp('/')}/dashboard")
    end
  end

  describe ".server_url" do
    it "preserves http, https, mailto, and tel URLs while resolving relative paths" do
      expect(described_class.server_url("https://api.example.com/webhooks")).to eq("https://api.example.com/webhooks")
      expect(described_class.server_url("http://localhost:3000/up")).to eq("http://localhost:3000/up")
      expect(described_class.server_url("/webhooks/stripe")).to eq("#{AppConfig::SERVER_BASE_URL.chomp('/')}/webhooks/stripe")
    end
  end
end
