# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1 Admin Recordings API", type: :request do
  let(:admin) { create(:user, :super_admin) }
  let(:token) { jwt_for(admin) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_super_admin_role(admin)
  end

  describe "GET /v1/admin/recordings" do
    it "lists recordings with transcript counts and char totals" do
      owner = create(:user, email: "speaker@example.com")
      atom = owner.atoms.create!(
        title: "Customer Discovery",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED
      )
      recording = Recording.create!(
        user: owner,
        atom: atom,
        title: "Discovery Call",
        status: RecordingConstants::Status::COMPLETED,
        duration_secs: 420
      )
      Recording::Transcript.create!(
        recording: recording,
        atom: atom,
        sequence_index: 0,
        text: "Hello customer"
      )

      get "/v1/admin/recordings", params: { search: "Discovery" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data.size).to eq(1)
      attrs = response_data.first.fetch("attributes")
      expect(attrs["id"]).to eq(recording.id)
      expect(attrs["atom_title"]).to eq("Customer Discovery")
      expect(attrs["transcript_chunks_count"]).to eq(1)
      expect(attrs["transcript_chars_count"]).to eq(14)
    end

    it "rejects non-admin users" do
      normal_user = create(:user)
      user_token = jwt_for(normal_user)
      allow(CacheService).to receive(:read).and_return(user_token)

      get "/v1/admin/recordings", headers: authorization_headers(user_token)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET/PUT /v1/admin/recordings/:id, reprocess & lifecycle transitions" do
    it "updates, reprocesses when eligible, rejects reprocess when unavailable, shows ordered chunks, and manages lifecycle" do
      owner = create(:user)
      atom = owner.atoms.create!(
        title: "Architecture Atom",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::FAILED
      )
      recording = Recording.create!(
        user: owner,
        atom: atom,
        title: "Architecture Review",
        status: RecordingConstants::Status::FAILED,
        duration_secs: 180
      )
      Recording::Transcript.create!(recording: recording, atom: atom, sequence_index: 1, text: "Second line")
      Recording::Transcript.create!(recording: recording, atom: atom, sequence_index: 0, text: "First line")

      put "/v1/admin/recordings/#{recording.id}", params: {
        recording: { title: "Updated Architecture Review", status: RecordingConstants::Status::COMPLETED }
      }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(recording.reload.title).to eq("Updated Architecture Review")
      expect(recording.status).to eq(RecordingConstants::Status::COMPLETED)

      post "/v1/admin/recordings/#{recording.id}/reprocess", headers: headers
      expect(response).to have_http_status(:ok)
      expect(atom.reload.status).to eq(AtomConstants::Status::PROCESSING)

      atom.update!(summary_blocks: [ { "type" => "heading", "content" => "Already done" } ])
      post "/v1/admin/recordings/#{recording.id}/reprocess", headers: headers
      expect(response).to have_http_status(:unprocessable_content)

      get "/v1/admin/recordings/#{recording.id}", headers: headers
      expect(response).to have_http_status(:ok)
      texts = response_data.dig("attributes", "transcripts").map { |c| c["text"] }
      expect(texts).to eq([ "First line", "Second line" ])

      post "/v1/admin/recordings/#{recording.id}/discard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(recording.reload.discarded?).to be(true)

      post "/v1/admin/recordings/#{recording.id}/undiscard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(recording.reload.discarded?).to be(false)

      delete "/v1/admin/recordings/#{recording.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Recording.with_discarded.find_by(id: recording.id)).to be_nil
    end
  end
end
