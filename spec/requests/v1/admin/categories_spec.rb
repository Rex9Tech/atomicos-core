# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1 Admin Categories API", type: :request do
  let(:admin) { create(:user, :super_admin) }
  let(:token) { jwt_for(admin) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_super_admin_role(admin)
  end

  describe "CRUD and lifecycle for neurons" do
    it "lists, creates, updates, discards, undiscards, and destroys neurons" do
      owner = create(:user)
      existing = owner.categories.create!(name: "Design Ops", position: 1)
      owner.atoms.create!(
        title: "Design Audit",
        source: AtomConstants::Source::NOTE,
        status: AtomConstants::Status::COMPLETED,
        category: existing
      )

      get "/v1/admin/categories", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.first.dig("attributes", "atoms_count")).to eq(1)

      post "/v1/admin/categories", params: {
        category: { name: "Engineering", position: 2, description: "Core technical notes" }
      }, headers: headers
      expect(response).to have_http_status(:created)
      created_id = response_data["id"]
      expect(response_data.dig("attributes", "slug")).to eq("engineering")

      put "/v1/admin/categories/#{created_id}", params: {
        category: { name: "Platform Engineering", position: 3 }
      }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(Category.find(created_id).name).to eq("Platform Engineering")

      post "/v1/admin/categories/#{created_id}/discard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Category.with_discarded.find(created_id).discarded?).to be(true)

      post "/v1/admin/categories/#{created_id}/undiscard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Category.find(created_id).discarded?).to be(false)

      delete "/v1/admin/categories/#{created_id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Category.with_discarded.find_by(id: created_id)).to be_nil
    end

    it "rejects non-admin users" do
      normal_user = create(:user)
      user_token = jwt_for(normal_user)
      allow(CacheService).to receive(:read).and_return(user_token)

      get "/v1/admin/categories", headers: authorization_headers(user_token)

      expect(response).to have_http_status(:forbidden)
    end
  end
end
