# frozen_string_literal: true

require "rails_helper"
require "base64"

RSpec.describe "Admin AtomicOS Dashboards (Administrate)", type: :request do
  let(:super_admin) { create(:user, :super_admin) }
  let(:headers) do
    encoded = Base64.strict_encode64("#{super_admin.username}:password123")
    { "HTTP_AUTHORIZATION" => "Basic #{encoded}" }
  end

  it "serves full super_admin index, show, new, and edit transparency for all domain resources" do
    category = super_admin.categories.create!(name: "Executive", position: 1)
    contact = super_admin.contacts.create!(email: "guts@example.com", display_name: "Guts")
    atom = super_admin.atoms.create!(
      title: "Board Alignment",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      category: category,
      keywords: [ "board", "Q1" ]
    )
    atom_contact = atom.atom_contacts.create!(
      contact: contact,
      source: ContactConstants::Source::CALENDAR,
      rsvp_status: ContactConstants::RsvpStatus::ACCEPTED
    )
    recording = super_admin.recordings.create!(
      title: "Board Alignment Recording",
      status: RecordingConstants::Status::COMPLETED,
      atom: atom,
      duration_secs: 120
    )
    transcript = recording.transcripts.create!(
      atom: atom,
      sequence_index: 0,
      text: "Confirmed budget.",
      segments: [ { "speaker" => "Rex", "text" => "Confirmed budget." } ]
    )

    [
      "/admin/users", "/admin/users/#{super_admin.id}", "/admin/users/new", "/admin/users/#{super_admin.id}/edit",
      "/admin/atoms", "/admin/atoms/#{atom.id}", "/admin/atoms/new", "/admin/atoms/#{atom.id}/edit",
      "/admin/categories", "/admin/categories/#{category.id}", "/admin/categories/new", "/admin/categories/#{category.id}/edit",
      "/admin/contacts", "/admin/contacts/#{contact.id}", "/admin/contacts/new", "/admin/contacts/#{contact.id}/edit",
      "/admin/atom_contacts", "/admin/atom_contacts/#{atom_contact.id}", "/admin/atom_contacts/new", "/admin/atom_contacts/#{atom_contact.id}/edit",
      "/admin/recordings", "/admin/recordings/#{recording.id}", "/admin/recordings/new", "/admin/recordings/#{recording.id}/edit",
      "/admin/recording/transcripts", "/admin/recording/transcripts/#{transcript.id}", "/admin/recording/transcripts/new", "/admin/recording/transcripts/#{transcript.id}/edit"
    ].each do |path|
      get path, headers: headers
      expect(response).to have_http_status(:ok), "Expected 200 OK for #{path}, got #{response.status}"
    end

    get "/admin/users/#{super_admin.id}", headers: headers
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(super_admin.jti)
  end

  it "serves settings, credit_transactions, ai, and client dashboards with full super_admin transparency" do
    setting = create(:setting)
    tx = CreditTransaction.create!(
      user: super_admin,
      kind: "grant",
      amount: 100,
      balance_after: 100,
      source: "signup"
    )
    profile = Ai::Profile.create!(key: "admin_check", name: "Admin Check", model: "deepseek-chat")
    price = Ai::Price.create!(provider: "deepseek", model: "deepseek-chat-test", currency: "usd")
    ai_run = Ai::Run.create!(
      profile: profile,
      user: super_admin,
      feature: "chat",
      provider: "deepseek",
      model: "deepseek-chat",
      status: "completed"
    )

    [
      "/admin/settings", "/admin/settings/#{setting.id}", "/admin/settings/#{setting.id}/edit",
      "/admin/credit_transactions", "/admin/credit_transactions/#{tx.id}",
      "/admin/ai/profiles", "/admin/ai/profiles/#{profile.id}", "/admin/ai/profiles/new", "/admin/ai/profiles/#{profile.id}/edit",
      "/admin/ai/prices", "/admin/ai/prices/#{price.id}", "/admin/ai/prices/new", "/admin/ai/prices/#{price.id}/edit",
      "/admin/ai/runs", "/admin/ai/runs/#{ai_run.id}",
      "/admin/client/logs", "/admin/client/versions", "/admin/client/user_versions"
    ].each do |path|
      get path, headers: headers
      expect(response).to have_http_status(:ok), "Expected 200 OK for #{path}, got #{response.status}"
    end
  end

  it "rejects non-superadmin admin role users from the Administrate portal" do
    normal_admin = create(:user, :admin)
    encoded = Base64.strict_encode64("#{normal_admin.username}:password123")

    get "/admin/atoms", headers: { "HTTP_AUTHORIZATION" => "Basic #{encoded}" }
    expect(response).to have_http_status(:unauthorized)
  end
end
