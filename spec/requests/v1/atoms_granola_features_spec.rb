# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1 Atoms Granola Features API", type: :request do
  let(:user) { create(:user) }
  let(:token) { jwt_for(user) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_permissions(user, "atoms", :read, :create, :update, :delete)
  end

  it "returns recap metrics on GET /v1/atoms/recap" do
    user.atoms.create!(
      title: "Standup",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      duration_secs: 900
    )

    get "/v1/atoms/recap", params: { period: "week" }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response_data.dig("recap", "atoms_count")).to eq(1)
    expect(response_data.dig("recap", "total_minutes")).to eq(15)
  end

  it "falls back safely when GET /v1/atoms/recap receives an invalid calendar date" do
    get "/v1/atoms/recap", params: { period: "week", start_date: "2026-13-45" }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response_data.dig("recap", "period")).to eq("week")
  end

  it "returns a prep brief on POST /v1/atoms/prep-brief" do
    post "/v1/atoms/prep-brief", params: { title: "Weekly Design Sync" }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response_data.dig("prep_brief", "title")).to eq("Weekly Design Sync")
    expect(response_data.dig("prep_brief", "has_history")).to be(false)
  end

  it "toggles reminder completion on PUT /v1/atoms/:id/reminders/:reminder_id and requires completed param" do
    atom = user.atoms.create!(
      title: "Launch Plan",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          { "id" => "rem_1", "title" => "Publish release notes", "kind" => "task", "completed" => false }
        ]
      }
    )

    put "/v1/atoms/#{atom.id}/reminders/rem_1", headers: headers
    expect(response).to have_http_status(:unprocessable_content)

    put "/v1/atoms/#{atom.id}/reminders/rem_1", params: { completed: true }, headers: headers

    expect(response).to have_http_status(:ok)
    reminders = response_data.dig("atom", "metadata", "reminders")
    expect(reminders.first["completed"]).to be(true)
    expect(atom.reload.metadata.reminders.first["completed"]).to be(true)
  end

  it "backfills rem_N ids on legacy reminders in serializer and allows toggling them" do
    atom = user.atoms.create!(
      title: "Legacy Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          { "title" => "Follow up with client", "kind" => "task", "completed" => false }
        ]
      }
    )

    get "/v1/atoms/#{atom.id}", headers: headers
    expect(response).to have_http_status(:ok)
    serialized_reminders = response_data.dig("atom", "metadata", "reminders")
    expect(serialized_reminders.first["id"]).to eq("rem_1")

    put "/v1/atoms/#{atom.id}/reminders/rem_1", params: { completed: true }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(atom.reload.metadata.reminders.first["id"]).to eq("rem_1")
    expect(atom.metadata.reminders.first["completed"]).to be(true)
  end

  it "confirms or dismisses proposed reminders on PUT /v1/atoms/:id/reminders/confirm and supports editing title and UTC time" do
    future_due = 2.hours.from_now.utc.change(usec: 0)
    second_due = 4.hours.from_now.utc.change(usec: 0)
    edited_due = 5.hours.from_now.utc.change(usec: 0)
    atom = user.atoms.create!(
      title: "Partner Call",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_1",
            "title" => "Send proposal",
            "kind" => "task",
            "status" => AtomConstants::ReminderStatus::PROPOSED,
            "due_at" => future_due.iso8601,
            "remind_at" => future_due.iso8601,
            "completed" => false
          },
          {
            "id" => "rem_2",
            "title" => "Noisy item",
            "kind" => "task",
            "status" => AtomConstants::ReminderStatus::PROPOSED,
            "due_at" => second_due.iso8601,
            "remind_at" => second_due.iso8601,
            "completed" => false
          }
        ]
      }
    )

    expect do
      put "/v1/atoms/#{atom.id}/reminders/confirm",
          params: { confirm_ids: [ "rem_1" ], dismiss_ids: [ "rem_2" ] },
          headers: headers
    end.to have_enqueued_job(Atoms::SendReminderPushJob).with(atom.id, "rem_1", future_due.to_i)

    expect(response).to have_http_status(:ok)
    reminders = atom.reload.metadata.reminders
    expect(reminders[0]["status"]).to eq(AtomConstants::ReminderStatus::CONFIRMED)
    expect(reminders[1]["status"]).to eq(AtomConstants::ReminderStatus::DISMISSED)

    put "/v1/atoms/#{atom.id}/reminders/rem_1",
        params: { title: "Send revised deck", due_at: edited_due.iso8601 },
        headers: headers
    expect(response).to have_http_status(:ok)
    expect(atom.reload.metadata.reminders[0]["title"]).to eq("Send revised deck")
    expect(atom.metadata.reminders[0]["due_at"]).to eq(edited_due.iso8601)

    post "/v1/atoms/#{atom.id}/share", headers: headers
    token_val = response_data.dig("atom", "share_token")
    get "/v1/shared-atoms/#{token_val}"
    expect(response).to have_http_status(:ok)
    expect(response_data.dig("shared_atom", "reminders").map { |r| r["id"] }).to eq([ "rem_1" ])
  end

  it "accepts all proposed reminders in one tap when PUT /v1/atoms/:id/reminders/confirm is called without lists" do
    due = 3.hours.from_now.utc.change(usec: 0)
    atom = user.atoms.create!(
      title: "Accept All Call",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_1",
            "title" => "Follow up",
            "kind" => "task",
            "status" => AtomConstants::ReminderStatus::PROPOSED,
            "due_at" => due.iso8601,
            "remind_at" => due.iso8601
          }
        ]
      }
    )

    expect do
      put "/v1/atoms/#{atom.id}/reminders/confirm", headers: headers
    end.to have_enqueued_job(Atoms::SendReminderPushJob).with(atom.id, "rem_1", due.to_i)

    expect(response).to have_http_status(:ok)
    expect(atom.reload.metadata.reminders.first["status"]).to eq(AtomConstants::ReminderStatus::CONFIRMED)
  end

  it "generates a follow-up draft on POST /v1/atoms/:id/follow-up-draft" do
    atom = user.atoms.create!(
      title: "Quarterly Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => "Reviewed Q2 hiring plan." } ]
    )
    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)

    post "/v1/atoms/#{atom.id}/follow-up-draft", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response_data.dig("draft", "subject")).to eq("Follow-up: Quarterly Sync")
    expect(response_data.dig("draft", "body")).to include("Reviewed Q2 hiring plan.")
  end

  it "enables, serves publicly, revokes, and clears share links on discard" do
    atom = user.atoms.create!(
      title: "Board Notes",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      note: "Private raw scratchpad",
      summary_blocks: [ { "type" => "summary", "text" => "Public takeaways." } ],
      keywords: [ "strategy", "q2" ],
      metadata: {
        "reminders" => [
          { "title" => "Share summary deck", "kind" => "task", "completed" => false }
        ]
      }
    )

    post "/v1/atoms/#{atom.id}/share", headers: headers
    expect(response).to have_http_status(:ok)
    share_token = response_data.dig("atom", "share_token")
    expect(share_token).to be_present
    expect(response_data.dig("atom", "share_url")).to include("/shared/#{share_token}")

    get "/v1/shared-atoms/#{share_token}"
    expect(response).to have_http_status(:ok)
    shared = response_data["shared_atom"]
    expect(shared["title"]).to eq("Board Notes")
    expect(shared["reminders"].first["id"]).to eq("rem_1")
    expect(shared).not_to have_key("note")
    expect(shared).not_to have_key("transcript_segments")

    atom.discard!
    expect(atom.reload.share_token).to be_nil
    get "/v1/shared-atoms/#{share_token}"
    expect(response).to have_http_status(:not_found)

    atom.undiscard!
    expect(atom.reload.share_token).to be_nil

    post "/v1/atoms/#{atom.id}/share", headers: headers
    new_token = response_data.dig("atom", "share_token")
    expect(new_token).to be_present

    delete "/v1/atoms/#{atom.id}/share", headers: headers
    expect(response).to have_http_status(:ok)
    expect(response_data.dig("atom", "share_token")).to be_nil

    get "/v1/shared-atoms/#{new_token}"
    expect(response).to have_http_status(:not_found)
  end

  it "enforces IAM :create permissions on create_prep_brief and create_follow_up_draft and scopes tenant access" do
    read_only_user = create(:user)
    read_only_token = jwt_for(read_only_user)
    read_only_headers = authorization_headers(read_only_token)
    allow(CacheService).to receive(:read).and_return(read_only_token)
    grant_permissions(read_only_user, "atoms", :read)

    owner_atom = user.atoms.create!(
      title: "Private Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED
    )
    read_only_atom = read_only_user.atoms.create!(
      title: "Read Only Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED
    )

    get "/v1/atoms/recap", headers: read_only_headers
    expect(response).to have_http_status(:ok)

    post "/v1/atoms/prep-brief", params: { title: "Roadmap" }, headers: read_only_headers
    expect(response).to have_http_status(:forbidden)

    post "/v1/atoms/#{read_only_atom.id}/follow-up-draft", headers: read_only_headers
    expect(response).to have_http_status(:forbidden)

    allow(CacheService).to receive(:read).and_return(token)
    post "/v1/atoms/#{owner_atom.id}/share", headers: headers
    expect(response).to have_http_status(:ok)

    other_user = create(:user)
    other_token = jwt_for(other_user)
    other_headers = authorization_headers(other_token)
    grant_permissions(other_user, "atoms", :read, :create, :update, :delete)
    allow(CacheService).to receive(:read).and_return(other_token)

    put "/v1/atoms/#{owner_atom.id}/reminders/rem_1", params: { completed: true }, headers: other_headers
    expect(response).to have_http_status(:not_found)

    post "/v1/atoms/#{owner_atom.id}/follow-up-draft", headers: other_headers
    expect(response).to have_http_status(:not_found)
  end

  it "lists confirmed reminders across all user atoms sorted by completion and due date" do
    user.atoms.create!(
      title: "Board Prep",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          { "id" => "r_done", "title" => "Send deck", "kind" => "task", "status" => AtomConstants::ReminderStatus::CONFIRMED, "completed" => true, "due_at" => "2026-12-09T10:00:00Z" },
          { "id" => "r_prop", "title" => "Unconfirmed item", "kind" => "task", "status" => AtomConstants::ReminderStatus::PROPOSED, "completed" => false },
          { "id" => "r_active", "title" => "Call investor", "kind" => "meeting", "status" => AtomConstants::ReminderStatus::CONFIRMED, "completed" => false, "due_at" => "2026-12-12T09:00:00Z" }
        ]
      }
    )

    get "/v1/atoms/reminders", headers: headers

    expect(response).to have_http_status(:ok)
    reminders = response_data.fetch("reminders")
    expect(reminders.map { |r| r["id"] }).to eq(%w[r_active r_done])
    expect(reminders.first["atom_title"]).to eq("Board Prep")
    expect(response_data.fetch("counts")).to eq("active" => 1, "completed" => 1, "total" => 2)
  end
end
