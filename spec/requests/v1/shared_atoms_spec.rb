# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1::SharedAtomsController", type: :request do
  let(:user) { create(:user, email: "private_owner@example.com") }

  it "serves kept shared atoms publicly without authentication and strictly filters fields" do
    atom = user.atoms.create!(
      title: "Architecture Review",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      duration_secs: 420,
      note: "Private scratchpad that must stay hidden",
      summary_blocks: [ { "type" => "summary", "text" => "Approved clean module split." } ],
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "Confidential transcript line" } ],
      keywords: %w[architecture rails],
      entities: { "people" => [ "Alice" ] },
      metadata: {
        "reminders" => [
          { "id" => "rem_1", "title" => "Send doc", "kind" => "task", "completed" => false }
        ],
        "failure_reason" => "internal debug note"
      },
      share_token: "public_share_token_123",
      shared_at: Time.current
    )

    get "/v1/shared-atoms/#{atom.share_token}"

    expect(response).to have_http_status(:ok)
    shared = response_data.fetch("shared_atom")
    expect(shared["title"]).to eq("Architecture Review")
    expect(shared["source"]).to eq(AtomConstants::Source::MEETING)
    expect(shared["duration_secs"]).to eq(420)
    expect(shared["summary_blocks"]).to eq([ { "type" => "summary", "text" => "Approved clean module split." } ])
    expect(shared["keywords"]).to eq(%w[architecture rails])
    expect(shared["reminders"]).to eq([
      { "id" => "rem_1", "title" => "Send doc", "kind" => "task", "status" => AtomConstants::ReminderStatus::CONFIRMED, "completed" => false }
    ])

    %w[user_id share_token metadata note transcript_segments entities category_id email].each do |private_key|
      expect(shared).not_to have_key(private_key)
    end
  end

  it "returns 404 for unknown, unshared, or discarded atoms" do
    user.atoms.create!(
      title: "Revoked Share",
      source: AtomConstants::Source::NOTE,
      status: AtomConstants::Status::COMPLETED,
      share_token: nil
    )

    discarded = user.atoms.create!(
      title: "Discarded Note",
      source: AtomConstants::Source::NOTE,
      status: AtomConstants::Status::COMPLETED,
      share_token: "discarded_token_999",
      shared_at: Time.current
    )
    discarded.discard!

    get "/v1/shared-atoms/nonexistent_token"
    expect(response).to have_http_status(:not_found)

    get "/v1/shared-atoms/discarded_token_999"
    expect(response).to have_http_status(:not_found)
  end

  it "renders Open Graph preview HTML and PNG image for shared and fallback tokens" do
    atom = user.atoms.create!(
      title: "Product Roadmap Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      duration_secs: 600,
      summary_blocks: [ { "type" => "summary", "text" => "Finalized Q2 goals and API stabilization priorities." } ],
      keywords: %w[roadmap api],
      share_token: "og_preview_token_456",
      shared_at: Time.current
    )

    get "/v1/shared-atoms/#{atom.share_token}/preview"
    expect(response).to have_http_status(:ok)
    expect(response.content_type).to include("text/html")
    expect(response.body).to include("og:title")
    expect(response.body).to include("Product Roadmap Sync")
    expect(response.body).to include("og:image")
    expect(response.body).to include("/v1/shared-atoms/#{atom.share_token}/og-image.png")
    expect(response.body).to include("twitter:card")

    get "/v1/shared-atoms/#{atom.share_token}/og-image.png"
    expect(response).to have_http_status(:ok)
    expect(response.content_type).to include("image/png")
    expect(response.body.bytesize).to be > 100
    expect(response.body.b.start_with?("\x89PNG\r\n\x1a\n".b)).to be true

    get "/v1/shared-atoms/nonexistent_token/og-image.png"
    expect(response).to have_http_status(:ok)
    expect(response.content_type).to include("image/png")
    expect(response.body.b.start_with?("\x89PNG\r\n\x1a\n".b)).to be true
  end

  it "strips duplicate leading title from preview description and OG summary" do
    atom = user.atoms.create!(
      title: "Meeting & Training Management Summary",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [
        { "type" => "markdown", "text" => "### **Meeting & Training Management Summary**\n\n- **Training Status:** Training is ongoing." }
      ],
      share_token: "dedup_title_token_789",
      shared_at: Time.current
    )

    metadata = Atoms::SharePreviewService.build_metadata(atom)
    expect(metadata[:title]).to eq("Meeting & Training Management Summary")
    expect(metadata[:description]).to start_with("Training Status: Training is ongoing.")
    expect(metadata[:description]).not_to include("Meeting & Training Management Summary")
  end
end
