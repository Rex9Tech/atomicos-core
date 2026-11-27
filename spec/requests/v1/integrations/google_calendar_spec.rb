require "rails_helper"

RSpec.describe "Google Calendar integration", type: :request do
  let(:user) { create(:user) }
  let(:token) { jwt_for(user) }
  let(:headers) { authorization_headers(token) }

  before do
    # Active-session enforcement: the platform session cache must hold this
    # request's token (same stub as the other authenticated request specs).
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    # IAM resource for the integration endpoints (created by the permissions
    # migration in every environment; granted here explicitly).
    grant_permissions(user, "google_calendar", :read, :create, :update, :delete)
  end

  describe "GET /v1/integrations/google_calendar" do
    it "reports not connected by default" do
      get "/v1/integrations/google_calendar", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["connected"]).to be(false)
      expect(response_data["alert_lead_minutes"]).to eq(10)
      expect(response_data["alerts_enabled"]).to be(true)
    end

    it "reports the connection once stored" do
      user.create_google_calendar_connection!(
        google_email: "me@example.com",
        refresh_token: "r",
        access_token: "a",
        connected_at: Time.current
      )

      get "/v1/integrations/google_calendar", headers: headers

      expect(response_data["connected"]).to be(true)
      expect(response_data["email"]).to eq("me@example.com")
    end
  end

  describe "GET /v1/integrations/google_calendar/authorize" do
    it "returns the consent URL with a signed, verifiable state" do
      # The endpoint is gated on real client credentials, which test envs
      # don't carry — stub the presence check.
      allow(Google::OauthClient).to receive(:configured?).and_return(true)

      get "/v1/integrations/google_calendar/authorize",
          params: { scheme: "atomic-uat" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["url"]).to include("accounts.google.com")

      state = URI.decode_www_form(URI.parse(response_data["url"]).query).to_h["state"]
      verified = Rails.application
                       .message_verifier(:google_calendar_oauth)
                       .verify(state)
      expect(verified["user_id"]).to eq(user.id)
      expect(verified["scheme"]).to eq("atomic-uat")
    end

    it "reports when the API credentials are missing" do
      get "/v1/integrations/google_calendar/authorize", headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "GET /v1/integrations/google_calendar/events" do
    it "asks for a reconnect when there is no connection" do
      get "/v1/integrations/google_calendar/events", headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response_meta["reconnect_required"]).to be(true)
    end

    it "returns normalized upcoming events from the API" do
      user.create_google_calendar_connection!(
        refresh_token: "r",
        access_token: "a",
        expires_at: 1.hour.from_now,
        connected_at: Time.current
      )
      client = instance_double(
        Google::CalendarClient,
        list_events: [ { "id" => "e1", "title" => "Standup" } ]
      )
      allow(Google::CalendarClient).to receive(:new).and_return(client)

      get "/v1/integrations/google_calendar/events", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["events"].first["title"]).to eq("Standup")
    end
  end

  describe "PATCH /v1/integrations/google_calendar/preferences" do
    it "persists alert preferences" do
      connection = user.create_google_calendar_connection!(
        refresh_token: "r",
        access_token: "a",
        connected_at: Time.current
      )

      patch "/v1/integrations/google_calendar/preferences",
            params: { alerts_enabled: false, alert_lead_minutes: 30 },
            headers: headers

      expect(response).to have_http_status(:ok)
      expect(connection.reload.alerts_enabled).to be(false)
      expect(connection.alert_lead_minutes).to eq(30)
    end
  end

  describe "DELETE /v1/integrations/google_calendar" do
    it "revokes and destroys the connection" do
      user.create_google_calendar_connection!(
        refresh_token: "r",
        access_token: "a",
        connected_at: Time.current
      )
      allow(RestClient::Request).to receive(:execute)

      delete "/v1/integrations/google_calendar", headers: headers

      expect(response).to have_http_status(:ok)
      expect(RestClient::Request).to have_received(:execute)
      expect(user.reload.google_calendar_connection).to be_nil
    end
  end

  describe "GET /integrations/google_calendar/callback" do
    it "rejects an invalid state" do
      get "/integrations/google_calendar/callback",
          params: { state: "bogus", code: "x" }

      expect(response).to have_http_status(:bad_request)
    end
  end
end
