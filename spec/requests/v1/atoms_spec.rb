# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1::Atoms", type: :request do
  let(:user) { create(:user) }
  let(:token) { jwt_for(user) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_permissions(user, "atoms", :read, :create, :update, :delete)
  end

  describe "GET /v1/atoms" do
    it "returns the user's atoms scoped by category when provided" do
      cat = user.categories.create!(name: "Board")
      in_cat = user.atoms.create!(title: "In Board", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED, category: cat)
      user.atoms.create!(title: "Other", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED)

      get "/v1/atoms", params: { category_id: cat.id }, headers: headers

      expect(response).to have_http_status(:ok)
      titles = response_data.map { |row| row.dig("attributes", "title") || row["title"] }
      expect(titles).to eq([ in_cat.title ])
    end
  end

  describe "POST /v1/atoms & PUT /v1/atoms/:id & DELETE /v1/atoms/:id" do
    it "creates, updates, and discards an atom" do
      post "/v1/atoms", params: {
        atom: {
          title: "Launch Plan",
          source: AtomConstants::Source::NOTE,
          status: AtomConstants::Status::COMPLETED,
          note: "Initial scope"
        }
      }, headers: headers

      expect(response).to have_http_status(:created)
      atom_id = response_data.dig("atom", "id") || response_data.dig("atom", "data", "id")
      expect(atom_id).to be_present

      put "/v1/atoms/#{atom_id}", params: {
        atom: { title: "Launch Plan v2" }
      }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(Atom.find(atom_id).title).to eq("Launch Plan v2")

      delete "/v1/atoms/#{atom_id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Atom.kept.find_by(id: atom_id)).to be_nil
    end

    it "keeps meeting timestamps immutable while allowing date updates on note atoms" do
      original_time = Time.zone.parse("2026-12-17T10:00:00Z")
      attempted_time = "2026-12-18T12:00:00Z"
      meeting = user.atoms.create!(
        title: "Recorded Sync",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        meeting_started_at: original_time
      )
      note = user.atoms.create!(
        title: "Planned Note",
        source: AtomConstants::Source::NOTE,
        status: AtomConstants::Status::PROCESSING
      )

      put "/v1/atoms/#{meeting.id}", params: {
        atom: { title: "Recorded Sync v2", meeting_started_at: attempted_time }
      }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(meeting.reload.title).to eq("Recorded Sync v2")
      expect(meeting.meeting_started_at).to eq(original_time)

      put "/v1/atoms/#{note.id}", params: {
        atom: { meeting_started_at: attempted_time }
      }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(note.reload.meeting_started_at).to eq(Time.zone.parse(attempted_time))
    end
  end

  describe "GET /v1/atoms/:id/speaker-suggestions" do
    it "returns cached suggested speakers when present" do
      atom = user.atoms.create!(
        title: "Standup",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        metadata: { "suggested_speakers" => [ "Rex", "Hysan" ] }
      )

      get "/v1/atoms/#{atom.id}/speaker-suggestions", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["suggestions"]).to eq([ "Rex", "Hysan" ])
    end
  end

  describe "POST /v1/atoms/from-note & /from-share" do
    it "creates note (preserving optional summary and tasks) and share atoms cleanly" do
      post "/v1/atoms/from-note", params: {
        title: "Quick Memo",
        note: "Remember Friday deck and send follow-up",
        summary: "Executive summary: prepare Friday deck.",
        tasks: [ "Prepare Friday deck", "Send follow-up" ]
      }, headers: headers
      expect(response).to have_http_status(:created)

      created = Atom.find(response_data.dig("atom", "id"))
      expect(created.summary_blocks).to eq([
        { "type" => AtomConstants::SummaryBlockType::SUMMARY, "text" => "Executive summary: prepare Friday deck." }
      ])
      expect(created.metadata.reminders.map { |r| r["title"] }).to eq([ "Prepare Friday deck", "Send follow-up" ])
      expect(created.metadata.reminders.all? { |r| r["kind"] == AtomConstants::ReminderKind::TASK && r["status"] == AtomConstants::ReminderStatus::PROPOSED }).to be(true)

      post "/v1/atoms/from-share", params: { text: "Shared executive brief", url: "https://example.com/brief" }, headers: headers
      expect(response).to have_http_status(:created)
    end

    it "derives a clean single-line note title without newlines or broken mid-word slices" do
      post "/v1/atoms/from-note", params: {
        note: "# Weekly Project Planning & Development\n\nMeeting notes about QA fixes"
      }, headers: headers
      expect(response).to have_http_status(:created)
      title = response_data.dig("atom", "title")
      expect(title).not_to include("\n")
      expect(title).to eq("Weekly Project Planning & Development")

      post "/v1/atoms/from-note", params: {
        title: "Custom Title\nLine Two",
        note: "Body content"
      }, headers: headers
      expect(response).to have_http_status(:created)
      expect(response_data.dig("atom", "title")).to eq("Custom Title Line Two")
    end
  end

  describe "non-admin IAM role enforcement" do
    it "grants access to standard user role with USER_ROLE_PERMISSIONS and blocks unauthorized users & admin routes" do
      standard_user = create(:user)
      standard_role = Iam::Role.find_or_create_by!(name: IamConstants::Role::USER)
      IamConstants::DefaultPermissions::USER.each do |entry|
        entry[:actions].each do |action|
          perm = Iam::Permission.find_or_create_by!(resource: entry[:resource], action: action)
          Iam::RolePermission.find_or_create_by!(role: standard_role, permission: perm)
        end
      end
      Iam::UserRole.find_or_create_by!(user: standard_user, role: standard_role)

      std_token = jwt_for(standard_user)
      std_headers = authorization_headers(std_token)
      allow(CacheService).to receive(:read).and_return(std_token)

      get "/v1/atoms", headers: std_headers
      expect(response).to have_http_status(:ok)

      get "/v1/categories", headers: std_headers
      expect(response).to have_http_status(:ok)

      post "/v1/recordings", params: { title: "User Role Recording" }, headers: std_headers
      expect(response).to have_http_status(:created)

      get "/v1/settings/public", headers: std_headers
      expect(response).to have_http_status(:ok)

      get "/v1/settings/preferences", headers: std_headers
      expect(response).to have_http_status(:ok)

      # Admin endpoint must be denied to standard user role
      get "/v1/admin/users", headers: std_headers
      expect(response).to have_http_status(:forbidden)

      # User with zero roles/permissions is blocked from AtomicOS resources
      bare_user = create(:user)
      bare_user.user_roles.destroy_all
      bare_token = jwt_for(bare_user)
      allow(CacheService).to receive(:read).and_return(bare_token)

      get "/v1/atoms", headers: authorization_headers(bare_token)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "cross-tenant asset IDOR protection" do
    it "blocks a user from attaching or creating an atom from another user's uploaded asset" do
      other_user = create(:user)
      other_asset = Asset.create!(
        name: "private-audio.m4a",
        url: "https://storage.example.com/user/#{other_user.id}/general/private-audio.m4a",
        storage_key: "user/#{other_user.id}/general/private-audio.m4a",
        creator: other_user,
        type: AssetConstants::AssetType::GENERAL,
        format: AssetConstants::AssetFormat::AUDIO,
        source: AssetConstants::AssetSource::UPLOAD,
        status: MediaConstants::Status::READY
      )

      post "/v1/atoms/from-asset", params: { asset_id: other_asset.id }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(other_asset.reload.assetable).to be_nil

      own_atom = user.atoms.create!(title: "My Atom", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED)
      post "/v1/atoms/#{own_atom.id}/assets", params: { asset_id: other_asset.id }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(other_asset.reload.assetable).to be_nil
    end
  end

  describe "additional V1::Atoms actions (show, from-url, from-asset, assets)" do
    it "shows own atom or returns 404 for foreign atom" do
      atom = user.atoms.create!(title: "Readable", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED)
      other_atom = create(:user).atoms.create!(title: "Secret", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED)

      get "/v1/atoms/#{atom.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.dig("atom", "title")).to eq("Readable")

      get "/v1/atoms/#{other_atom.id}", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "validates and creates an atom from URL via ContentFetchService" do
      post "/v1/atoms/from-url", params: { url: "" }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)

      allow(ContentFetchService).to receive(:fetch).and_return(
        ContentFetchService::Result.new(title: "Release Blog", description: "Launch notes", text: "We shipped v2.", error: nil)
      )
      allow(Ai::RunService).to receive(:execute_summarize).and_return({ error: "skip ai" })

      post "/v1/atoms/from-url", params: { url: "https://example.com/release" }, headers: headers
      expect(response).to have_http_status(:created)
      expect(response_data.dig("atom", "source")).to eq(AtomConstants::Source::URL)
    end

    it "creates an atom from an owned audio asset and manages attached atom assets" do
      audio_asset = Asset.create!(
        name: "voice-memo.m4a",
        url: "https://storage.example.com/user/#{user.id}/general/voice-memo.m4a",
        storage_key: "user/#{user.id}/general/voice-memo.m4a",
        creator: user,
        type: AssetConstants::AssetType::GENERAL,
        format: AssetConstants::AssetFormat::AUDIO,
        source: AssetConstants::AssetSource::UPLOAD,
        status: MediaConstants::Status::READY,
        duration_secs: 45
      )

      user.update!(credits: 0)
      post "/v1/atoms/from-asset", params: { asset_id: audio_asset.id }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(response_data["insufficient_credits"]).to be(true)
      failed_atom = user.atoms.order(created_at: :desc).first
      expect(failed_atom.status).to eq(AtomConstants::Status::FAILED)
      expect(failed_atom.metadata.failure_reason).to eq("insufficient_credits")

      user.update!(credits: 10)
      expect do
        post "/v1/atoms/from-asset", params: { asset_id: audio_asset.id, title: "Voice Memo" }, headers: headers
      end.to have_enqueued_job(Atoms::ProcessAssetContentJob)
      expect(response).to have_http_status(:created)

      atom_id = response_data.dig("atom", "id")
      get "/v1/atoms/#{atom_id}/assets", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data["assets"].size).to eq(1)

      extra_doc = Asset.create!(
        name: "deck.pdf",
        url: "https://storage.example.com/user/#{user.id}/attachment/deck.pdf",
        storage_key: "user/#{user.id}/attachment/deck.pdf",
        creator: user,
        type: AssetConstants::AssetType::ATTACHMENT,
        format: AssetConstants::AssetFormat::DOC,
        source: AssetConstants::AssetSource::UPLOAD,
        status: MediaConstants::Status::READY
      )

      post "/v1/atoms/#{atom_id}/assets", params: { asset_id: extra_doc.id }, headers: headers
      expect(response).to have_http_status(:created)

      delete "/v1/atoms/#{atom_id}/assets/#{extra_doc.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Asset.exists?(extra_doc.id)).to be(false)
    end
  end

  describe "POST /v1/atoms/:id/speakers/assign" do
    it "assigns speaker to owner or creates an email-optional contact and queues voice learning" do
      atom = user.atoms.create!(
        title: "Board Call",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        transcript_segments: [
          { "speaker" => "Blazing Fox", "text" => "Welcome everyone.", "start" => 0.0, "end" => 3.0 },
          { "speaker" => "Burning Tiger", "text" => "Thanks for joining.", "start" => 3.2, "end" => 6.0 }
        ]
      )

      expect do
        post "/v1/atoms/#{atom.id}/speakers/assign", params: {
          old_speaker: "Blazing Fox",
          new_speaker: user.name.presence || "Owner Name",
          is_owner: true
        }, headers: headers
      end.to have_enqueued_job(Atoms::LearnSpeakerVoiceJob).with(
        atom.id,
        user.name.presence || "Owner Name",
        SpeechConstants::VoiceTarget::USER,
        user.id
      )
      expect(response).to have_http_status(:ok)

      expect do
        post "/v1/atoms/#{atom.id}/speakers/assign", params: {
          old_speaker: "Burning Tiger",
          new_speaker: "Min Min",
          is_owner: false
        }, headers: headers
      end.to have_enqueued_job(Atoms::LearnSpeakerVoiceJob)
      expect(response).to have_http_status(:ok)

      created_contact = user.contacts.find_by!(display_name: "Min Min")
      expect(created_contact.email).to be_nil
      expect(atom.reload.transcript_segments.last["speaker"]).to eq("Min Min")
    end
  end
end
