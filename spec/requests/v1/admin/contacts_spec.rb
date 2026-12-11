# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1 Admin Contacts API", type: :request do
  let(:admin) { create(:user, :super_admin) }
  let(:token) { jwt_for(admin) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_super_admin_role(admin)
  end

  describe "CRUD and lifecycle for contacts" do
    it "lists, filters, shows, creates, auto-links, updates, discards, undiscards, and destroys contacts" do
      owner = create(:user)
      linked_account = create(:user, email: "casca@example.com", name: "Casca")
      existing = owner.contacts.create!(email: "guts@example.com", display_name: "Guts")
      atom = owner.atoms.create!(
        title: "Design Audit",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED
      )
      atom.atom_contacts.create!(contact: existing, source: ContactConstants::Source::CALENDAR)

      get "/v1/admin/contacts", params: { search: "guts", linked: "false" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.size).to eq(1)
      expect(response_data.first.dig("attributes", "atoms_count")).to eq(1)
      expect(response_data.first.dig("attributes", "linked")).to be(false)

      get "/v1/admin/contacts/#{existing.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.dig("attributes", "email")).to eq("guts@example.com")

      post "/v1/admin/contacts", params: {
        contact: {
          user_id: owner.id,
          email: "casca@example.com",
          display_name: "Casca Captain"
        }
      }, headers: headers
      expect(response).to have_http_status(:created)
      created_id = response_data["id"]
      expect(response_data.dig("attributes", "linked_user_id")).to eq(linked_account.id)
      expect(response_data.dig("attributes", "linked")).to be(true)

      put "/v1/admin/contacts/#{created_id}", params: {
        contact: { display_name: "Casca Updated" }
      }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(Contact.find(created_id).display_name).to eq("Casca Updated")

      post "/v1/admin/contacts/#{created_id}/discard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Contact.with_discarded.find(created_id).discarded?).to be(true)

      get "/v1/admin/contacts", params: { discarded: "true" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.map { |r| r["id"] }).to include(created_id)

      post "/v1/admin/contacts/#{created_id}/undiscard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Contact.find(created_id).discarded?).to be(false)

      delete "/v1/admin/contacts/#{created_id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Contact.with_discarded.find_by(id: created_id)).to be_nil
    end

    it "returns 422 when creating with invalid target user or duplicate email" do
      owner = create(:user)
      owner.contacts.create!(email: "dup@example.com")

      post "/v1/admin/contacts", params: {
        contact: { user_id: SecureRandom.uuid, email: "new@example.com" }
      }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)

      post "/v1/admin/contacts", params: {
        contact: { user_id: owner.id, email: "dup@example.com" }
      }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "rejects non-admin users" do
      normal_user = create(:user)
      user_token = jwt_for(normal_user)
      allow(CacheService).to receive(:read).and_return(user_token)

      get "/v1/admin/contacts", headers: authorization_headers(user_token)

      expect(response).to have_http_status(:forbidden)
    end
  end
end
