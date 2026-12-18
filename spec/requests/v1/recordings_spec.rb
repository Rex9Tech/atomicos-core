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

  it "records client upload failures, notifies owner, and recovers saved transcripts" do
    super_admin_role = Iam::Role.find_or_create_by!(name: IamConstants::Role::SUPER_ADMIN) do |role|
      role.description = "Super Administrator"
      role.system = true
    end
    admin = create(:user, email: "ops_admin@example.com")
    Iam::UserRole.find_or_create_by!(user: admin, role: super_admin_role)

    post "/v1/recordings", params: { title: "Sai Long Sync" }, headers: headers
    recording_id = response_data.dig("recording", "id") || response_data.dig("recording", "data", "id")

    post "/v1/recordings/#{recording_id}/transcripts", params: {
      sequence_index: 0,
      text: "Important quarterly planning transcript."
    }, headers: headers
    expect(response).to have_http_status(:ok)

    post "/v1/recordings/#{recording_id}/finish", params: { duration_secs: 6274, has_audio: true }, headers: headers
    expect(response).to have_http_status(:ok)

    allow(NotificationService::Center).to receive(:notify).and_call_original

    expect do
      post "/v1/recordings/#{recording_id}/upload-failed", params: {
        reason: "Payload Too Large",
        status_code: 413,
        file_size_bytes: 200_768_000,
        duration_secs: 6274
      }, headers: headers.merge("X-Platform" => "ios")
    end.to have_enqueued_job(Recordings::SummarizeAtomJob)

    expect(Client::Log.count).to eq(0)
    expect(response).to have_http_status(:ok)
    recording = Recording.find(recording_id)
    expect(recording.metadata.upload_failure_status).to eq(413)
    expect(recording.metadata.upload_failure_reason).to eq("Payload Too Large")
    expect(recording.atom.reload.metadata.diarization_queued).to be(false)

    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(user_id: user.id, send_push: true, send_socket: true, send_email: false)
    )
    expect(NotificationService::Center).not_to have_received(:notify).with(
      hash_including(user_id: admin.id)
    )
  end

  it "keeps atom processing without partial fallback summary when upload failure is transient (HTTP 503)" do
    post "/v1/recordings", params: { title: "Transient Network Drop" }, headers: headers
    recording_id = response_data.dig("recording", "id") || response_data.dig("recording", "data", "id")

    post "/v1/recordings/#{recording_id}/transcripts", params: {
      sequence_index: 0,
      text: "Opening sentence before network hiccup."
    }, headers: headers
    expect(response).to have_http_status(:ok)

    post "/v1/recordings/#{recording_id}/finish", params: { duration_secs: 140, has_audio: true }, headers: headers
    expect(response).to have_http_status(:ok)

    allow(NotificationService::Center).to receive(:notify).and_call_original

    expect do
      post "/v1/recordings/#{recording_id}/upload-failed", params: {
        reason: "Upload failed (HTTP 503)",
        status_code: 503,
        file_size_bytes: 600_000,
        duration_secs: 140
      }, headers: headers
    end.not_to have_enqueued_job(Recordings::SummarizeAtomJob)

    expect(response).to have_http_status(:ok)
    recording = Recording.find(recording_id)
    expect(recording.metadata.upload_failure_status).to eq(503)
    expect(recording.atom.reload.metadata.diarization_queued).to be(true)
    expect(recording.atom.status).to eq(AtomConstants::Status::PROCESSING)
  end

  it "registers incremental audio segments and enqueues segment assembly on finish or final segment" do
    post "/v1/recordings", params: { title: "Segmented Townhall" }, headers: headers
    recording_id = response_data.dig("recording", "id") || response_data.dig("recording", "data", "id")

    seg0 = create(
      :asset,
      creator: user,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "user/#{user.id}/seg0.m4a",
      url: "https://storage.example.com/seg0.m4a",
      name: "seg0.m4a",
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "m4a",
      source: AssetConstants::AssetSource::UPLOAD
    )

    post "/v1/recordings/#{recording_id}/segments", params: {
      asset_id: seg0.id,
      sequence_index: 0,
      duration_secs: 300,
      started_at_secs: 0,
      ended_at_secs: 300
    }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response_data["total_segments"]).to eq(1)
    expect(Recording.find(recording_id).metadata.audio_segments.first["asset_id"]).to eq(seg0.id)

    post "/v1/recordings/#{recording_id}/transcripts", params: {
      sequence_index: 0,
      text: "Townhall transcript notes."
    }, headers: headers
    expect(response).to have_http_status(:ok)

    expect do
      post "/v1/recordings/#{recording_id}/finish", params: {
        duration_secs: 615,
        segments_complete: true
      }, headers: headers
    end.to have_enqueued_job(Atoms::AssembleRecordingSegmentsJob).with(recording_id, anything)

    expect(response).to have_http_status(:ok)
    recording = Recording.find(recording_id)
    expect(recording.atom.metadata.diarization_queued).to be(true)

    # Late-arriving final segment also enqueues assembly when segments_finalized is still false
    seg1 = create(
      :asset,
      creator: user,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "user/#{user.id}/seg1.m4a",
      url: "https://storage.example.com/seg1.m4a",
      name: "seg1.m4a",
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "m4a",
      source: AssetConstants::AssetSource::UPLOAD
    )

    expect do
      post "/v1/recordings/#{recording_id}/segments", params: {
        asset_id: seg1.id,
        sequence_index: 1,
        duration_secs: 315,
        is_final: true
      }, headers: headers
    end.to have_enqueued_job(Atoms::AssembleRecordingSegmentsJob).with(recording_id, anything)

    expect(response).to have_http_status(:ok)
    expect(Recording.find(recording_id).metadata.audio_segments.size).to eq(2)
  end

  it "keeps caption-off recording atom in processing state while waiting for uploaded audio" do
    post "/v1/recordings", params: { title: "Captions Off Session" }, headers: headers
    recording_id = response_data.dig("recording", "id") || response_data.dig("recording", "data", "id")

    post "/v1/recordings/#{recording_id}/finish", params: {
      duration_secs: 180,
      has_audio: true,
      transcript: ""
    }, headers: headers

    expect(response).to have_http_status(:ok)
    atom = Recording.find(recording_id).atom
    expect(atom.status).to eq(AtomConstants::Status::PROCESSING)
    expect(atom.recording_status).to eq(AtomConstants::RecordingStatus::PROCESSING)
  end

  it "propagates recording stt_language and request locale from create and finish to the atom for MMI diarization" do
    my_headers = headers.merge("X-Locale" => "my")
    post "/v1/recordings", params: { title: "MMI Burmese Sync", language: "my-MM" }, headers: my_headers
    expect(response).to have_http_status(:created)
    recording_id = response_data.dig("recording", "id") || response_data.dig("recording", "data", "id")
    expect(Recording.find(recording_id).metadata.stt_language).to eq("my-MM")

    post "/v1/recordings/#{recording_id}/finish", params: { duration_secs: 45, has_audio: true }, headers: my_headers
    expect(response).to have_http_status(:ok)
    atom = Recording.find(recording_id).atom
    expect(atom.metadata.stt_language).to eq("my-MM")
    expect(atom.metadata.locale).to eq("my")
  end
end
