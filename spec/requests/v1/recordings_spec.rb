# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1::Recordings", type: :request do
  let(:user) { create(:user) }
  let(:token) { jwt_for(user) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_permissions(user, "recordings", :read, :create, :update, :delete)
  end

  it "creates a recording, appends transcript slices, and finishes into an atom" do
    post "/v1/recordings", params: { title: "Board Sync" }, headers: headers
    expect(response).to have_http_status(:created)
    recording_id = response_data.dig("recording", "id") || response_data.dig("recording", "data", "id")
    expect(recording_id).to be_present

    post "/v1/recordings/#{recording_id}/transcripts", params: {
      sequence_index: 0,
      started_at_secs: 0,
      ended_at_secs: 15,
      segments: [ { speaker: "Speaker 1", text: "Let us meet Saturday 5pm." } ]
    }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(response_data["transcripts"]).to be_an(Array)
    stored = Recording::Transcript.find(response_data["transcripts"].first["id"])
    expect(stored.segments.first["speaker"]).to eq("Blazing Fox")

    expect do
      post "/v1/recordings/#{recording_id}/finish", params: { duration_secs: 15 }, headers: headers
    end.to have_enqueued_job(Recordings::SummarizeAtomJob)

    expect(response).to have_http_status(:ok)
    expect(Recording.find(recording_id).atom_id).to be_present
  end
end
