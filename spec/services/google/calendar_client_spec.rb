require "rails_helper"

RSpec.describe Google::CalendarClient do
  let(:user) { create(:user) }
  let(:connection) do
    user.create_google_calendar_connection!(
      google_email: "me@example.com",
      refresh_token: "refresh-tok",
      access_token: "access-tok",
      expires_at: 1.hour.from_now,
      connected_at: Time.current
    )
  end
  let(:client) { described_class.new(connection) }

  describe "#list_events" do
    let(:time_min) { Time.utc(2026, 11, 30, 10, 0, 0) }
    let(:time_max) { Time.utc(2026, 12, 7, 10, 0, 0) }
    let(:payload) do
      {
        "items" => [
          {
            "id" => "evt-1",
            "status" => "confirmed",
            "summary" => "Product Sync",
            "start" => { "dateTime" => "2026-12-01T09:00:00Z" },
            "end" => { "dateTime" => "2026-12-01T09:30:00Z" },
            "htmlLink" => "https://calendar.google.com/event?eid=1"
          },
          {
            "id" => "evt-cancelled",
            "status" => "cancelled",
            "summary" => "Cancelled Meeting",
            "start" => { "dateTime" => "2026-12-01T11:00:00Z" }
          }
        ]
      }.to_json
    end

    it "passes timeMin, timeMax, singleEvents and orderBy inside headers[:params] for RestClient" do
      captured_args = nil
      allow(RestClient::Request).to receive(:execute) do |**args|
        captured_args = args
        instance_double(RestClient::Response, body: payload)
      end

      events = client.list_events(time_min: time_min, time_max: time_max)

      expect(captured_args).not_to have_key(:params)
      expect(captured_args.dig(:headers, :params)).to include(
        timeMin: time_min.iso8601,
        timeMax: time_max.iso8601,
        singleEvents: "true",
        orderBy: "startTime",
        maxResults: 50
      )
      expect(events.size).to eq(1)
      expect(events.first).to include(
        "id" => "evt-1",
        "title" => "Product Sync",
        "all_day" => false,
        "link" => "https://calendar.google.com/event?eid=1"
      )
    end
  end
end
