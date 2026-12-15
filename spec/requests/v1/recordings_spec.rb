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

  it "defers summarization when finish reports has_audio=true until audio upload enqueues diarization" do
    grant_permissions(user, "atoms", :read, :create, :update)
    post "/v1/recordings", params: { title: "Deferred Sync" }, headers: headers
    recording_id = response_data.dig("recording", "id") || response_data.dig("recording", "data", "id")

    post "/v1/recordings/#{recording_id}/transcripts", params: {
      sequence_index: 0,
      started_at_secs: 0,
      ended_at_secs: 10,
      segments: [ { speaker: "Speaker 1", text: "Reviewing action items." } ]
    }, headers: headers
    expect(response).to have_http_status(:ok)

    expect do
      post "/v1/recordings/#{recording_id}/finish", params: { duration_secs: 10, has_audio: true }, headers: headers
    end.to have_enqueued_job(Recordings::SummarizeFallbackJob)
       .and have_enqueued_job(Recordings::SummarizeAtomJob).exactly(0).times

    expect(response).to have_http_status(:ok)
    atom = Recording.find(recording_id).atom
    expect(atom.status).to eq(AtomConstants::Status::PROCESSING)
    expect(atom.metadata["diarization_queued"]).to be(true)

    audio_asset = create(
      :asset,
      creator: user,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "recordings/deferred.wav",
      url: "https://storage.example.com/deferred.wav",
      name: "deferred.wav",
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "wav",
      source: AssetConstants::AssetSource::UPLOAD
    )

    expect do
      post "/v1/atoms/#{atom.id}/assets", params: { asset_id: audio_asset.id }, headers: headers
    end.to have_enqueued_job(Atoms::DiarizeTranscriptJob)

    expect(response).to have_http_status(:created)
  end

  it "stores calendar contacts on recording creation and attaches resolved contacts on finish" do
    attendee_user = create(:user, email: "guts@example.com", name: "Guts", confirmed_at: Time.current)

    post "/v1/recordings", params: {
      title: "Guts Sync",
      contacts: [
        { email: attendee_user.email, name: "guts", rsvp_status: "accepted" },
        { email: "guest@partner.io", name: "Partner Guest", rsvp_status: "tentative" }
      ]
    }, headers: headers
    expect(response).to have_http_status(:created)
    recording_id = response_data.dig("recording", "id") || response_data.dig("recording", "data", "id")

    allow(SocketService::Client).to receive(:broadcast)

    post "/v1/recordings/#{recording_id}/finish", params: {
      duration_secs: 60,
      transcript: "Guts reviewed the Q4 roadmap."
    }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(SocketService::Client).to have_received(:broadcast).with(
      hash_including(
        data: hash_including(
          type: NotificationConstants::NotificationType::RECORDING_COMPLETED,
          silent: true
        )
      )
    )

    contacts = response_data.dig("atom", "contacts")
    expect(contacts.size).to eq(2)
    expect(contacts.map { |entry| entry["email"] }).to match_array([ "guts@example.com", "guest@partner.io" ])
    expect(contacts.find { |entry| entry["email"] == "guts@example.com" }["display_name"]).to eq("Guts")
    expect(response_data.dig("atom", "participants_count")).to eq(3)
  end
end
