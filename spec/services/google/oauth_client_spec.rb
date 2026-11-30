require "rails_helper"

RSpec.describe Google::OauthClient do
  it "builds the consent URL with offline access, calendar scopes and state" do
    uri = URI.parse(described_class.authorize_url(state: "signed-state"))
    params = URI.decode_www_form(uri.query).to_h

    expect(uri.host).to eq("accounts.google.com")
    expect(params["state"]).to eq("signed-state")
    expect(params["response_type"]).to eq("code")
    expect(params["access_type"]).to eq("offline")
    expect(params["prompt"]).to eq("consent")
    expect(params["scope"]).to include("calendar.events")
    expect(params["scope"]).to include("calendar.readonly")
    expect(params["redirect_uri"])
      .to end_with("/integrations/google_calendar/callback")
  end

  it "is not configured without client credentials" do
    expect(described_class.configured?).to be(false)
  end

  describe ".exchange_code" do
    it "POSTs the token request form-encoded (Google rejects it as JSON otherwise)" do
      stub_const("AppConfig::GOOGLE_CALENDAR_CLIENT_ID", "test-client")
      stub_const("AppConfig::GOOGLE_CALENDAR_CLIENT_SECRET", "test-secret")

      captured = nil
      fake_response = double(body: { "access_token" => "at" }.to_json)
      allow(RestClient::Request).to receive(:execute) do |**args|
        captured = args
        fake_response
      end

      described_class.exchange_code("auth-code-123")

      expect(captured[:url]).to eq("https://oauth2.googleapis.com/token")
      expect(captured[:headers][:content_type])
        .to eq("application/x-www-form-urlencoded")
      expect(captured[:payload]).to include("grant_type=authorization_code")
      expect(captured[:payload]).to include("code=auth-code-123")
      expect(captured[:payload]).to include("client_id=test-client")
      expect(captured[:payload]).to include("client_secret=test-secret")
    end
  end
end
