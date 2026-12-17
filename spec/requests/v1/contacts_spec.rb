# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1 Contacts API", type: :request do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:token) { jwt_for(user) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_permissions(user, IamConstants::Resource::CONTACTS, :read)
  end

  it "lists workspace contacts and returns contact details with linked meetings and notes" do
    contact = user.contacts.create!(display_name: "Alice Tan", email: "alice@example.com")
    meeting = user.atoms.create!(title: "Product Sync", source: AtomConstants::Source::MEETING, status: AtomConstants::Status::COMPLETED)
    note = user.atoms.create!(title: "Alice 1:1 Prep", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED)
    AtomContact.create!(atom: meeting, contact: contact, source: ContactConstants::Source::CALENDAR)
    AtomContact.create!(atom: note, contact: contact, source: ContactConstants::Source::MENTION)
    foreign_contact = other_user.contacts.create!(display_name: "Secret", email: "secret@example.com")

    get "/v1/contacts", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response_data.map { |row| row["id"] }).to eq([ contact.id ])
    expect(response_data.first["atoms_count"]).to eq(2)

    get "/v1/contacts/#{contact.id}", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response_data["display_name"]).to eq("Alice Tan")
    expect(response_data["atoms"].map { |a| a["id"] }).to match_array([ meeting.id, note.id ])

    get "/v1/contacts/#{foreign_contact.id}", headers: headers
    expect(response).to have_http_status(:not_found)
  end
end
