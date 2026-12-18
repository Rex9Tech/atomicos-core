# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1::AiController", type: :request do
  let(:user) { create(:user, credits: 100.0) }
  let(:token) { jwt_for(user) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_permissions(user, IamConstants::Resource::CHAT_MESSAGES, :create, :read, :update, :delete)
    (AiConstants::ProfileKey::ALL + AiConstants::SlashPresetKey::ALL).each do |key|
      create(:ai_profile, key: key, name: key.capitalize)
    end
  end

  def provider_response(content, prompt_tokens: 10, completion_tokens: 20)
    {
      AiConstants::ResponseKeys::CHOICES => [
        { AiConstants::ResponseKeys::MESSAGE => { AiConstants::ResponseKeys::CONTENT => content } }
      ],
      AiConstants::UsageKeys::USAGE => {
        AiConstants::UsageKeys::PROMPT_TOKENS => prompt_tokens,
        AiConstants::UsageKeys::COMPLETION_TOKENS => completion_tokens,
        AiConstants::UsageKeys::TOTAL_TOKENS => prompt_tokens + completion_tokens
      }
    }
  end

  describe "authentication and IAM authorization" do
    it "returns 401 when unauthenticated" do
      post "/v1/ai/chat", params: { message: "Hello" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns 403 when lacking chat_messages permission" do
      restricted = create(:user, credits: 50.0)
      restricted_token = jwt_for(restricted)
      allow(CacheService).to receive(:read).and_return(restricted_token)

      get "/v1/ai/rooms", headers: authorization_headers(restricted_token)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "POST /v1/ai/chat" do
    let!(:room) { create(:chat_room, user: user, title: "Workspace") }

    it "returns 422 when message is blank" do
      post "/v1/ai/chat", params: { room_id: room.id, message: "   " }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 422 when user has insufficient credits" do
      user.update!(credits: 0)

      post "/v1/ai/chat", params: { room_id: room.id, message: "Hello AI" }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response_data["insufficient_credits"]).to be(true)
    end

    it "strips system_prompt for non-admin users and queues AI response" do
      msg = create(:chat_message, room: room, role: "user", content: "Hello AI")
      fake_job = instance_double(ActiveJob::Base, job_id: "job-123")
      result = Chat::MessageService::Result.new(message: msg, job: fake_job, operation_id: "op-123")

      allow(Chat::MessageService).to receive(:queue_ai_response!).and_return(result)

      post "/v1/ai/chat",
           params: { room_id: room.id, message: "Hello AI", system_prompt: "Override!", atom_title: "Sync" },
           headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["status"]).to eq("queued")
      expect(response_data["job_id"]).to eq("job-123")
      expect(Chat::MessageService).to have_received(:queue_ai_response!).with(
        hash_including(user: user, room: room, content: "Hello AI", system_prompt: nil, atom_title: "Sync")
      )
    end

    it "allows system_prompt for admin users" do
      grant_admin_role(user)
      msg = create(:chat_message, room: room, role: "user", content: "Admin ask")
      fake_job = instance_double(ActiveJob::Base, job_id: "job-adm")
      result = Chat::MessageService::Result.new(message: msg, job: fake_job, operation_id: "op-adm")

      allow(Chat::MessageService).to receive(:queue_ai_response!).and_return(result)

      post "/v1/ai/chat",
           params: { room_id: room.id, message: "Admin ask", system_prompt: "Strict prompt" },
           headers: headers

      expect(response).to have_http_status(:ok)
      expect(Chat::MessageService).to have_received(:queue_ai_response!).with(
        hash_including(system_prompt: "Strict prompt")
      )
    end

    it "returns 404 for another user's room" do
      other_room = create(:chat_room)

      post "/v1/ai/chat", params: { room_id: other_room.id, message: "Sneaky" }, headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "returns 422 on Chat::MessageService::Error and 503 on enqueue failure" do
      allow(Chat::MessageService).to receive(:queue_ai_response!)
        .and_raise(Chat::MessageService::Error, "Room is currently processing")
      post "/v1/ai/chat", params: { room_id: room.id, message: "Busy check" }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(response_data["processing"]).to be(true)

      allow(Chat::MessageService).to receive(:queue_ai_response!)
        .and_raise(ActiveJob::EnqueueError, "Queue offline")
      post "/v1/ai/chat", params: { room_id: room.id, message: "Queue check" }, headers: headers
      expect(response).to have_http_status(:service_unavailable)
    end

    it "forwards calendar_snapshot transiently into the background job without persisting it" do
      snapshot = {
        connected: true,
        horizon_days: 180,
        window_start: "2026-12-17T17:00:00Z",
        window_end: "2027-06-16T16:59:59Z",
        events: [
          {
            title: "Nova Quarterly Review",
            starts_at: "2027-02-01T03:00:00Z",
            ends_at: "2027-02-01T04:00:00Z",
            all_day: false,
            contacts: [ "Harris" ]
          }
        ]
      }

      post "/v1/ai/chat",
           params: {
             room_id: room.id,
             message: "When is my next Nova meeting?",
             calendar_snapshot: snapshot
           },
           as: :json,
           headers: headers

      expect(response).to have_http_status(:ok)
      created_message = room.messages.where(role: AiConstants::ChatRole::USER).order(:created_at).last
      expect(created_message.metadata).not_to have_key("calendar_snapshot")
      expect(Chat::ProcessMessageJob).to have_been_enqueued.with(
        created_message.id,
        calendar_snapshot: {
          "connected" => true,
          "horizon_days" => 180,
          "window_start" => "2026-12-17T17:00:00Z",
          "window_end" => "2027-06-16T16:59:59Z",
          "events" => [
            {
              "title" => "Nova Quarterly Review",
              "starts_at" => "2027-02-01T03:00:00Z",
              "ends_at" => "2027-02-01T04:00:00Z",
              "all_day" => false,
              "contacts" => [ "Harris" ]
            }
          ]
        }
      )
    end
  end

  describe "GET /v1/ai/history" do
    it "returns room messages in chronological order" do
      room = create(:chat_room, user: user)
      older = create(:chat_message, room: room, content: "First", created_at: 2.minutes.ago)
      newer = create(:chat_message, room: room, content: "Second", created_at: 1.minute.ago)

      get "/v1/ai/history", params: { room_id: room.id }, headers: headers

      expect(response).to have_http_status(:ok)
      ids = response_data.map { |item| item["id"] }
      expect(ids).to eq([ older.id, newer.id ])
    end

    it "returns 404 when room_id belongs to another user" do
      other_room = create(:chat_room)

      get "/v1/ai/history", params: { room_id: other_room.id }, headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "DELETE /v1/ai/clear and PUT /v1/ai/rename" do
    let!(:room) { create(:chat_room, user: user, title: "Old Title") }

    it "clears messages when idle and returns 422 when room is processing" do
      create(:chat_message, room: room, content: "Hi")

      delete "/v1/ai/clear", params: { room_id: room.id }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(room.messages.count).to eq(0)

      create(:chat_message, room: room, role: AiConstants::ChatRole::USER, content: "Pending question", metadata: { "status" => AiConstants::ChatStatus::PROCESSING })
      delete "/v1/ai/clear", params: { room_id: room.id }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "renames room or rejects blank title" do
      put "/v1/ai/rename", params: { room_id: room.id, title: "" }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)

      put "/v1/ai/rename", params: { room_id: room.id, title: "New Title" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(room.reload.title).to eq("New Title")
    end
  end

  describe "GET /v1/ai/rooms, POST /v1/ai/rooms, and DELETE /v1/ai/rooms/:id" do
    it "lists only current user's rooms, isolates others, and filters by scope, category, and search" do
      general = user.general_category || user.categories.create!(name: "General", slug: "general")
      product = user.categories.create!(name: "Product")
      general_room = create(:chat_room, user: user, title: "General Sync", category: nil, updated_at: 2.minutes.ago)
      product_room = create(:chat_room, user: user, title: "Roadmap Chat", category: product, updated_at: 1.minute.ago)
      create(:chat_room, title: "Theirs")

      get "/v1/ai/rooms", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data.map { |r| r["id"] }).to eq([ product_room.id, general_room.id ])

      get "/v1/ai/rooms", params: { scope: "general" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.map { |r| r["id"] }).to eq([ general_room.id ])

      get "/v1/ai/rooms", params: { category_id: general.id }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.map { |r| r["id"] }).to eq([ general_room.id ])

      get "/v1/ai/rooms", params: { category_id: product.id, search: "Roadmap" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.map { |r| r["id"] }).to eq([ product_room.id ])

      get "/v1/ai/rooms", params: { category_id: SecureRandom.uuid }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data).to eq([])
    end

    it "creates fresh room or reuses a category room" do
      category = Category.create!(user: user, name: "Product")

      post "/v1/ai/rooms", params: { title: "Scratch" }, headers: headers
      expect(response).to have_http_status(:created)

      post "/v1/ai/rooms", params: { category_id: category.id, title: "Product Neuron" }, headers: headers
      expect(response).to have_http_status(:created)
      first_cat_room_id = response_data.dig("room", "id")

      post "/v1/ai/rooms", params: { category_id: category.id, title: "Ignored Title" }, headers: headers
      expect(response).to have_http_status(:created)
      expect(response_data.dig("room", "id")).to eq(first_cat_room_id)

      post "/v1/ai/rooms", params: { category_id: category.id, title: "Second Thread", create_new: true }, headers: headers
      expect(response).to have_http_status(:created)
      expect(response_data.dig("room", "id")).not_to eq(first_cat_room_id)
      expect(response_data.dig("room", "category_id")).to eq(category.id)
    end

    it "deletes own room, blocks busy room, and returns 404 for foreign room" do
      room = create(:chat_room, user: user)
      other_room = create(:chat_room)

      delete "/v1/ai/rooms/#{other_room.id}", headers: headers
      expect(response).to have_http_status(:not_found)

      busy_msg = create(:chat_message, room: room, role: AiConstants::ChatRole::USER, content: "Queued question", metadata: { "status" => AiConstants::ChatStatus::QUEUED })
      delete "/v1/ai/rooms/#{room.id}", headers: headers
      expect(response).to have_http_status(:unprocessable_content)

      busy_msg.destroy!
      delete "/v1/ai/rooms/#{room.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(Chat::Room.exists?(room.id)).to be(false)
    end
  end

  describe "POST /v1/ai/summarize, /v1/ai/translate, and /v1/ai/analyze" do
    it "summarizes explicit text and atom context with room persistence" do
      room = create(:chat_room, user: user)
      atom = user.atoms.create!(
        title: "Roadmap Call",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        note: "Discussed Q2 shipping dates."
      )

      allow(Ai::Providers::Client).to receive(:chat).and_return(provider_response("**Short Summary**"))

      post "/v1/ai/summarize", params: { text: "" }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)

      post "/v1/ai/summarize", params: { atom_id: atom.id, room_id: room.id }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data["summary"]).to eq("**Short Summary**")
      expect(room.messages.count).to eq(2)
    end

    it "returns 500 when summarize provider returns an error" do
      allow(Ai::Providers::Client).to receive(:chat).and_return({ error: "Upstream timeout" })

      post "/v1/ai/summarize", params: { text: "Some text" }, headers: headers
      expect(response).to have_http_status(:internal_server_error)
    end

    it "translates text or validates text presence" do
      post "/v1/ai/translate", params: { text: "", language: "my" }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)

      allow(Ai::Providers::Client).to receive(:chat).and_return(provider_response("မင်္ဂလာပါ"))
      post "/v1/ai/translate", params: { text: "Hello", language: "my" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data["translation"]).to eq("မင်္ဂလာပါ")
    end

    it "analyzes text with TOON decoding for sentiment, entities, and keywords" do
      toon_payload = "```toon\nsentiment: positive\nconfidence: 90\nkey_emotions[2]: optimistic,focused\n```"
      allow(Ai::Providers::Client).to receive(:chat).and_return(provider_response(toon_payload))

      post "/v1/ai/analyze", params: { text: "Great launch today!", type: "sentiment" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["analysis"]).to include("sentiment: positive")
      expect(response_data["structured"]).to eq(
        "sentiment" => "positive",
        "confidence" => 90,
        "key_emotions" => %w[optimistic focused]
      )
    end

    it "uses the analyze Ai::Profile model even when ai.gemini_model setting differs" do
      Ai::Profile.find_by!(key: AiConstants::ProfileKey::ANALYZE).update!(
        provider: AiConstants::Provider::GEMINI,
        model: "gemini-3.5-flash-lite"
      )
      allow(SettingService).to receive(:get).and_call_original
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_GEMINI_MODEL).and_return("gemini-3.5-flash")

      allow(Ai::Providers::Client).to receive(:chat).and_return(provider_response("Insight"))

      post "/v1/ai/analyze", params: { text: "Quarterly metrics review" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(Ai::Providers::Client).to have_received(:chat).with(
        hash_including(provider: AiConstants::Provider::GEMINI, model: "gemini-3.5-flash-lite")
      )
      expect(Ai::Run.order(:created_at).last.model).to eq("gemini-3.5-flash-lite")
    end
  end

  describe "POST /v1/ai/decisions, /v1/ai/tasks, and /v1/ai/report" do
    it "extracts TOON decisions and formats markdown" do
      toon = <<~TOON
        ```toon
        decisions[1]{title,detail}:
          Ship v2,"Approved for Friday release"
        ```
      TOON
      allow(Ai::Providers::Client).to receive(:chat).and_return(provider_response(toon))

      post "/v1/ai/decisions", params: { text: "We decided to ship v2 on Friday." }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["decisions"]).to eq([ { "title" => "Ship v2", "detail" => "Approved for Friday release" } ])
      expect(response_data["markdown"]).to include("- **Ship v2**: Approved for Friday release")
      expect(Ai::Run.order(:created_at).last.profile&.key).to eq(AiConstants::SlashPresetKey::DECISIONS)
    end

    it "extracts TOON tasks and falls back to Markdown bullet tasks when formatting checklists" do
      toon = <<~TOON
        ```toon
        tasks[1]{title}:
          Update changelog
        ```
      TOON
      allow(Ai::Providers::Client).to receive(:chat).and_return(provider_response(toon))

      post "/v1/ai/tasks", params: { text: "Please update changelog today." }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["tasks"]).to eq([ { "title" => "Update changelog" } ])
      expect(response_data["markdown"]).to include("- [ ] Update changelog")
      expect(Ai::Run.order(:created_at).last.profile&.key).to eq(AiConstants::SlashPresetKey::ACTION_PLAN)

      markdown_reply = "- [ ] Confirm venue\n- Send calendar invites"
      allow(Ai::Providers::Client).to receive(:chat).and_return(provider_response(markdown_reply))

      post "/v1/ai/tasks", params: { text: "We need to confirm venue and send calendar invites." }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data["tasks"]).to eq([
        { "title" => "Confirm venue" },
        { "title" => "Send calendar invites" }
      ])
    end

    it "builds TOON report and formats report markdown" do
      toon = <<~TOON
        ```toon
        summary: Sprint completed on schedule.
        key_points[1]: Zero critical bugs
        action_items[1]: Monitor latency
        risks[1]: Traffic spike on Monday
        ```
      TOON
      allow(Ai::Providers::Client).to receive(:chat).and_return(provider_response(toon))

      post "/v1/ai/report", params: { text: "Sprint retro notes." }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data.dig("report", "summary")).to eq("Sprint completed on schedule.")
      expect(response_data["markdown"]).to include("### Key Points", "### Action Items", "### Risks")
      expect(Ai::Run.order(:created_at).last.profile&.key).to eq(AiConstants::SlashPresetKey::EXEC_BRIEF)
    end

    it "returns 422 for blank text across structured endpoints" do
      %w[/v1/ai/decisions /v1/ai/tasks /v1/ai/report].each do |path|
        post path, params: { text: "  " }, headers: headers
        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe "GET /v1/ai/presets and /slash routing" do
    let!(:room) { create(:chat_room, user: user, title: "CEO Ask") }

    it "returns seeded CEO slash presets" do
      get "/v1/ai/presets", headers: headers

      expect(response).to have_http_status(:ok)
      presets = response_data.fetch("presets")
      commands = presets.map { |item| item["command"] }
      expect(commands).to include("/exec-brief", "/follow-up", "/decisions", "/action-plan", "/board-update")
    end

    it "routes leading slash commands to the matching seeded CEO profile" do
      msg = create(:chat_message, room: room, role: "user", content: "/exec-brief focus on sales")
      fake_job = instance_double(ActiveJob::Base, job_id: "job-slash")
      result = Chat::MessageService::Result.new(message: msg, job: fake_job, operation_id: "op-slash")
      allow(Chat::MessageService).to receive(:queue_ai_response!).and_return(result)

      post "/v1/ai/chat",
           params: { room_id: room.id, message: "/exec-brief focus on sales" },
           headers: headers

      expect(response).to have_http_status(:ok)
      expect(Chat::MessageService).to have_received(:queue_ai_response!).with(
        hash_including(profile_key: AiConstants::SlashPresetKey::EXEC_BRIEF)
      )
    end

    it "auto-selects matching CEO AI profile for natural knowledge requests without explicit slash commands" do
      msg = create(:chat_message, room: room, role: "user", content: "Summarize today's meetings")
      fake_job = instance_double(ActiveJob::Base, job_id: "job-auto")
      result = Chat::MessageService::Result.new(message: msg, job: fake_job, operation_id: "op-auto")
      allow(Chat::MessageService).to receive(:queue_ai_response!).and_return(result)

      post "/v1/ai/chat",
           params: { room_id: room.id, message: "Summarize today's meetings" },
           headers: headers

      expect(response).to have_http_status(:ok)
      expect(Chat::MessageService).to have_received(:queue_ai_response!).with(
        hash_including(profile_key: AiConstants::SlashPresetKey::EXEC_BRIEF)
      )
    end
  end

  describe "POST /v1/ai/voice-command" do
    it "returns 422 when transcript is blank" do
      post "/v1/ai/voice-command", params: { transcript: "  " }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "routes navigation commands and inferred CEO profile ask commands cleanly" do
      space = user.categories.create!(name: "Football")

      post "/v1/ai/voice-command",
           params: { transcript: "Open Football space atom go" },
           headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data.dig("command", "action")).to eq(AiConstants::VoiceCommandAction::OPEN_SPACE)
      expect(response_data.dig("command", "target_id")).to eq(space.id)

      post "/v1/ai/voice-command",
           params: { transcript: "I am going to the football meeting brief me on past meetings" },
           headers: headers

      expect(response).to have_http_status(:ok)
      expect(response_data.dig("command", "action")).to eq(AiConstants::VoiceCommandAction::ASK)
      expect(response_data.dig("command", "profile_key")).to eq(AiConstants::SlashPresetKey::ONE_ON_ONE)
    end
  end
end
