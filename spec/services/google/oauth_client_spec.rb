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
end
