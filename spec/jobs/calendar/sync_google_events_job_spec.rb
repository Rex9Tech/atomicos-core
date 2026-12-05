# frozen_string_literal: true

require "rails_helper"

RSpec.describe Calendar::SyncGoogleEventsJob do
  include ActiveJob::TestHelper

  let(:user) { create(:user) }
  let!(:connection) do
    GoogleCalendarConnection.create!(
      user: user,
      google_email: user.email,
      access_token: "access-token",
      refresh_token: "refresh-token",
      expires_at: 1.hour.from_now,
      alerts_enabled: true,
      alert_lead_minutes: 10
    )
  end

  it "stores synced meetings in UTC, enqueues exact reminder time, and discards canceled events" do
    start_utc = 2.hours.from_now.utc.change(usec: 0)
    end_utc = start_utc + 30.minutes

    client = instance_double(Google::CalendarClient)
    allow(Google::CalendarClient).to receive(:new).with(connection).and_return(client)
    allow(client).to receive(:sync_events).and_return(
      items: [
        {
          "id" => "evt-1",
          "status" => "confirmed",
          "title" => "Board Sync",
          "start_at_utc" => start_utc,
          "end_at_utc" => end_utc,
          "all_day" => false,
          "link" => "https://meet.google.com/abc-def",
          "description" => "Agenda"
        },
        {
          "id" => "evt-cancelled",
          "status" => "cancelled",
          "title" => "Old Meeting",
          "start_at_utc" => nil,
          "end_at_utc" => nil,
          "all_day" => false,
          "link" => nil,
          "description" => nil
        }
      ],
      next_sync_token: "sync-token-2"
    )

    canceled_event = CalendarEvent.create!(
      user: user,
      title: "Old Meeting",
      source: "google_calendar",
      external_id: "evt-cancelled",
      start_at: 3.hours.from_now.utc
    )

    described_class.perform_now(connection.id)

    synced = CalendarEvent.find_by!(user: user, source: "google_calendar", external_id: "evt-1")
    expect(synced.title).to eq("Board Sync")
    expect(synced.start_at.utc.to_i).to eq(start_utc.to_i)
    expect(synced.meeting_url).to eq("https://meet.google.com/abc-def")
    expect(canceled_event.reload.discarded?).to be(true)
    expect(connection.reload.sync_token).to eq("sync-token-2")

    enqueued = queue_adapter.enqueued_jobs.select { |job| job["job_class"] == "Calendar::SendMeetingReminderJob" }
    expect(enqueued.size).to eq(1)
    expect(enqueued.first["arguments"]).to eq([ synced.id, start_utc.to_i ])
  end

  it "clears stale sync_token and falls back to windowed sync on 410 SyncTokenExpiredError" do
    connection.update!(sync_token: "stale-token")
    client = instance_double(Google::CalendarClient)
    allow(Google::CalendarClient).to receive(:new).with(connection).and_return(client)

    calls = 0
    allow(client).to receive(:sync_events) do |**args|
      calls += 1
      raise Google::CalendarClient::SyncTokenExpiredError if calls == 1

      expect(args[:sync_token]).to be_nil
      { items: [], next_sync_token: "fresh-token" }
    end

    described_class.perform_now(connection.id)
    expect(connection.reload.sync_token).to eq("fresh-token")
  end
end
