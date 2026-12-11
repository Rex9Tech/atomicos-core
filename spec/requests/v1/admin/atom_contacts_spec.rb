# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1 Admin Atom Contacts API", type: :request do
  let(:admin) { create(:user, :super_admin) }
  let(:token) { jwt_for(admin) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_super_admin_role(admin)
  end

  describe "CRUD and lifecycle for atom_contacts" do
    it "lists, filters, shows, creates, updates, discards, undiscards, and destroys atom_contacts" do
      owner = create(:user)
      contact_one = owner.contacts.create!(email: "guts@example.com", display_name: "Guts")
      contact_two = owner.contacts.create!(email: "casca@example.com", display_name: "Casca")
      atom = owner.atoms.create!(
        title: "Board Alignment",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED
      )
      existing = atom.atom_contacts.create!(
        contact: contact_one,
        source: ContactConstants::Source::CALENDAR,
        rsvp_status: ContactConstants::RsvpStatus::ACCEPTED,
        speaker_label: "Guts"
      )

      get "/v1/admin/atom_contacts", params: {
        search: "Board",
        source: ContactConstants::Source::CALENDAR,
        rsvp_status: ContactConstants::RsvpStatus::ACCEPTED
      }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.size).to eq(1)
      expect(response_data.first.dig("attributes", "atom_title")).to eq("Board Alignment")
      expect(response_data.first.dig("attributes", "contact_email")).to eq("guts@example.com")

      get "/v1/admin/atom_contacts/#{existing.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.dig("attributes", "speaker_label")).to eq("Guts")

      post "/v1/admin/atom_contacts", params: {
        atom_contact: {
          atom_id: atom.id,
          contact_id: contact_two.id,
          source: ContactConstants::Source::MANUAL,
          rsvp_status: ContactConstants::RsvpStatus::TENTATIVE,
          speaker_label: "Speaker 2"
        }
      }, headers: headers
      expect(response).to have_http_status(:created)
      created_id = response_data["id"]

      put "/v1/admin/atom_contacts/#{created_id}", params: {
        atom_contact: {
          rsvp_status: ContactConstants::RsvpStatus::ACCEPTED,
          speaker_label: "Casca"
        }
      }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(AtomContact.find(created_id).speaker_label).to eq("Casca")

      post "/v1/admin/atom_contacts/#{created_id}/discard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(AtomContact.with_discarded.find(created_id).discarded?).to be(true)

      get "/v1/admin/atom_contacts", params: { discarded: "true" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.map { |r| r["id"] }).to include(created_id)

      post "/v1/admin/atom_contacts/#{created_id}/undiscard", headers: headers
      expect(response).to have_http_status(:ok)
      expect(AtomContact.find(created_id).discarded?).to be(false)

      delete "/v1/admin/atom_contacts/#{created_id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(AtomContact.with_discarded.find_by(id: created_id)).to be_nil
    end

    it "rejects non-admin users" do
      normal_user = create(:user)
      user_token = jwt_for(normal_user)
      allow(CacheService).to receive(:read).and_return(user_token)

      get "/v1/admin/atom_contacts", headers: authorization_headers(user_token)

      expect(response).to have_http_status(:forbidden)
    end
  end
end
