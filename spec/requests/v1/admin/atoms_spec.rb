# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1 Admin Atoms API", type: :request do
  let(:admin) { create(:user, :super_admin) }
  let(:token) { jwt_for(admin) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_super_admin_role(admin)
  end

  describe "GET /v1/admin/atoms" do
    it "lists atoms with filters and cross-tenant metadata" do
      owner = create(:user, email: "founder@example.com")
      category = owner.categories.create!(name: "Executive")
      meeting_atom = owner.atoms.create!(
        title: "Board Alignment",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        duration_secs: 900,
        category: category
      )
      owner.atoms.create!(
        title: "Scratch Note",
        source: AtomConstants::Source::NOTE,
        status: AtomConstants::Status::DRAFT
      )

      get "/v1/admin/atoms", params: { source: "meeting", search: "Board" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data.size).to eq(1)
      attrs = response_data.first.fetch("attributes")
      expect(attrs["id"]).to eq(meeting_atom.id)
      expect(attrs["user_email"]).to eq("founder@example.com")
      expect(attrs["category_name"]).to eq("Executive")
    end

    it "rejects non-admin users" do
      normal_user = create(:user)
      user_token = jwt_for(normal_user)
      allow(CacheService).to receive(:read).and_return(user_token)

      get "/v1/admin/atoms", headers: authorization_headers(user_token)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "POST /v1/admin/atoms & PUT /v1/admin/atoms/:id & lifecycle transitions" do
    it "creates, updates (including share revocation), shows detail, discards, undiscards, and permanently destroys an atom" do
      owner = create(:user)
      category = owner.categories.create!(name: "Roadmap")

      post "/v1/admin/atoms", params: {
        atom: {
          user_id: owner.id,
          category_id: category.id,
          title: "Q4 Planning",
          source: AtomConstants::Source::NOTE,
          status: AtomConstants::Status::COMPLETED,
          note: "Key milestones",
          keywords: %w[q4 roadmap]
        }
      }, headers: headers
      expect(response).to have_http_status(:created)
      atom = Atom.find(response_data["id"])
      expect(atom.user_id).to eq(owner.id)
      atom.update!(share_token: "revoke-me-token", shared_at: Time.current)

      put "/v1/admin/atoms/#{atom.id}", params: {
        atom: {
          title: "Q4 Updated Plan",
          revoke_share: true
        }
      }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(atom.reload.title).to eq("Q4 Updated Plan")
      expect(atom.share_token).to be_nil

      get "/v1/admin/atoms/#{atom.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.dig("attributes", "note")).to eq("Key milestones")
      expect(response_data.dig("attributes", "keywords")).to eq(%w[q4 roadmap])

      post "/v1/admin/atoms/#{atom.id}/discard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(atom.reload.discarded?).to be(true)

      get "/v1/admin/atoms", params: { discarded: "true" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.map { |row| row["id"] }).to include(atom.id)

      post "/v1/admin/atoms/#{atom.id}/undiscard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(atom.reload.discarded?).to be(false)

      delete "/v1/admin/atoms/#{atom.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Atom.with_discarded.find_by(id: atom.id)).to be_nil
    end
  end
end
