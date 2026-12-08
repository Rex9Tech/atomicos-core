# spec/requests/v1/recordings_reprocess_spec.rb
#
# POST /v1/recordings/:id/reprocess - re-runs the AI summary for a finished
# recording whose summary never landed (provider hiccup, exhausted retries).
# The job itself is idempotent (skips when a summary exists), so the endpoint
# additionally refuses early with a clear message when there is nothing to do.
require "rails_helper"

RSpec.describe "Recording reprocess", type: :request do
  let(:user) { create(:user) }
  let(:token) { jwt_for(user) }
  let(:headers) { authorization_headers(token) }

  before do
    # Active-session enforcement: the platform session cache must hold this
    # request's token (same stub as the other authenticated request specs).
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_permissions(user, "recordings", :read, :create)
  end

  def finished_recording_with(transcript:, summary: [])
    atom = user.atoms.create!(
      title: "Weekly sync",
      source: "meeting",
      status: "completed",
      recording_status: "completed",
      transcript_segments: transcript,
      summary_blocks: summary
    )
    user.recordings.create!(title: "Weekly sync", status: "completed", atom: atom)
  end

  it "re-enqueues the summary job when a transcript exists and no summary landed" do
    recording = finished_recording_with(
      transcript: [ { "speaker" => "Speaker", "text" => "Hello team" } ]
    )

    expect do
      post "/v1/recordings/#{recording.id}/reprocess", headers: headers
    end.to have_enqueued_job(Recordings::SummarizeAtomJob)
      .with(recording.atom.id, "Hello team", anything)

    expect(response).to have_http_status(:ok)
    expect(response_data["recording"]).to be_present
  end

  it "refuses when a summary already exists" do
    recording = finished_recording_with(
      transcript: [ { "speaker" => "Speaker", "text" => "Hello team" } ],
      summary: [ { "type" => "summary", "text" => "Done" } ]
    )

    expect do
      post "/v1/recordings/#{recording.id}/reprocess", headers: headers
    end.not_to have_enqueued_job(Recordings::SummarizeAtomJob)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(JSON.parse(response.body).dig("status", "error")).to be_present
  end

  it "refuses read-only users without recordings:create permission" do
    read_only = create(:user)
    read_token = jwt_for(read_only)
    allow(CacheService).to receive(:read).and_return(read_token)
    grant_permissions(read_only, "recordings", :read)
    recording = read_only.recordings.create!(title: "Weekly sync", status: "completed")

    post "/v1/recordings/#{recording.id}/reprocess", headers: authorization_headers(read_token)

    expect(response).to have_http_status(:forbidden)
  end

  it "refuses when there is no transcript to summarize" do
    recording = finished_recording_with(transcript: [])

    post "/v1/recordings/#{recording.id}/reprocess", headers: headers

    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "404s for another user's recording" do
    other = create(:user)
    recording = other.recordings.create!(title: "Not mine", status: "completed")

    post "/v1/recordings/#{recording.id}/reprocess", headers: headers

    expect(response).to have_http_status(:not_found)
  end
end
