# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Google Calendar Webhook", type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:user) }
  let!(:connection) do
    GoogleCalendarConnection.create!(
      user: user,
      google_email: user.email,
      refresh_token: "refresh-token",
      watch_channel_id: "channel-123",
      watch_resource_id: "resource-456",
      watch_token: "secret-channel-token"
    )
  end

  it "returns 401 when channel token does not match" do
    post "/webhooks/google_calendar",
         headers: {
           "X-Goog-Channel-ID" => "channel-123",
           "X-Goog-Channel-Token" => "wrong-token",
           "X-Goog-Resource-State" => "exists"
         }

    expect(response).to have_http_status(:unauthorized)
  end

  it "acknowledges initial sync ping without enqueuing delta sync" do
    post "/webhooks/google_calendar",
         headers: {
           "X-Goog-Channel-ID" => "channel-123",
           "X-Goog-Channel-Token" => "secret-channel-token",
           "X-Goog-Resource-State" => "sync"
         }

    expect(response).to have_http_status(:ok)
    enqueued = queue_adapter.enqueued_jobs.select { |job| job["job_class"] == "Calendar::SyncGoogleEventsJob" }
    expect(enqueued).to be_empty
  end

  it "enqueues Calendar::SyncGoogleEventsJob when resource state is exists" do
    post "/webhooks/google_calendar",
         headers: {
           "X-Goog-Channel-ID" => "channel-123",
           "X-Goog-Channel-Token" => "secret-channel-token",
           "X-Goog-Resource-State" => "exists"
         }

    expect(response).to have_http_status(:ok)
    enqueued = queue_adapter.enqueued_jobs.select { |job| job["job_class"] == "Calendar::SyncGoogleEventsJob" }
    expect(enqueued.size).to eq(1)
    expect(enqueued.first["arguments"]).to eq([ connection.id ])
  end
end
