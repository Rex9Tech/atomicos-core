# frozen_string_literal: true

require "rails_helper"

RSpec.describe Chat::MessageService do
  let(:user) { create(:user) }
  let(:room) { create(:chat_room, user: user) }
  let!(:profile) { Ai::ProfileService.resolve!(AiConstants::ProfileKey::CHAT) }

  describe ".queue_ai_response!" do
    it "persists queued user message and enqueues background job" do
      expect {
        result = described_class.queue_ai_response!(
          user: user,
          room: room,
          content: "Explain quantum computing in one sentence."
        )

        expect(result.message).to be_persisted
        expect(result.message.role).to eq(AiConstants::ChatRole::USER)
        expect(result.message.ai_status).to eq(Chat::Message::STATUSES[:queued])
        expect(result.message.ai_profile).to eq(profile)
        expect(result.message.metadata["locale"]).to eq("en")
        expect(result.job).to be_present
      }.to have_enqueued_job(Chat::ProcessMessageJob)
    end

    it "raises error if room is already busy processing" do
      create(:chat_message, room: room, role: "user", metadata: { "status" => "processing" })

      expect {
        described_class.queue_ai_response!(
          user: user,
          room: room,
          content: "Another prompt"
        )
      }.to raise_error(Chat::MessageService::Error, /already/i)
    end

    it "chunks long prompts into sequential user messages sharing split_id" do
      long_prompt = "Alpha " * 400 + "\n\n" + "Beta " * 400

      result = described_class.queue_ai_response!(
        user: user,
        room: room,
        content: long_prompt
      )

      expect(result.messages.size).to be > 1
      expect(result.message).to eq(result.messages.last)
      expect(result.message.ai_status).to eq(Chat::Message::STATUSES[:queued])

      split_ids = result.messages.map { |m| m.metadata[AiConstants::ChunkMetadata::SPLIT_ID] }
      expect(split_ids.uniq.size).to eq(1)
      expect(split_ids.first).to be_present

      result.messages.each_with_index do |m, idx|
        expect(m.metadata[AiConstants::ChunkMetadata::CHUNK_INDEX]).to eq(idx)
        expect(m.metadata[AiConstants::ChunkMetadata::TOTAL_CHUNKS]).to eq(result.messages.size)
      end
    end
  end

  describe ".process_ai_response!" do
    let(:user_message) do
      room.messages.create!(
        role: AiConstants::ChatRole::USER,
        content: "Hello",
        ai_profile: profile,
        ai_status: Chat::Message::STATUSES[:queued]
      )
    end

    it "completes execution and creates assistant response" do
      fake_response = {
        "id" => "resp-123",
        "choices" => [ { "message" => { "content" => "Hello! How can I assist you today?" } } ],
        "usage" => { "prompt_tokens" => 5, "completion_tokens" => 9, "total_tokens" => 14 }
      }
      allow(Ai::RunService).to receive(:execute_chat).and_return(fake_response)

      described_class.process_ai_response!(user_message.id)

      expect(user_message.reload.ai_status).to eq(Chat::Message::STATUSES[:completed])
      assistant_message = Chat::Message.find(user_message.ai_assistant_message_id)
      expect(assistant_message.role).to eq(AiConstants::ChatRole::ASSISTANT)
      expect(assistant_message.content).to eq("Hello! How can I assist you today?")
    end

    it "chunks long assistant response into multiple assistant messages" do
      long_response = ("Insightful paragraph about mindfulness and meditation. " * 30 + "\n\n") * 3
      fake_response = {
        "id" => "resp-456",
        "choices" => [ { "message" => { "content" => long_response } } ],
        "usage" => { "prompt_tokens" => 5, "completion_tokens" => 500, "total_tokens" => 505 }
      }
      allow(Ai::RunService).to receive(:execute_chat).and_return(fake_response)

      described_class.process_ai_response!(user_message.id)

      expect(user_message.reload.ai_status).to eq(Chat::Message::STATUSES[:completed])
      assistant_messages = room.messages.where(role: AiConstants::ChatRole::ASSISTANT).chronological
      expect(assistant_messages.size).to be > 1
      expect(user_message.ai_assistant_message_id).to eq(assistant_messages.first.id)

      split_ids = assistant_messages.map { |m| m.metadata[AiConstants::ChunkMetadata::SPLIT_ID] }
      expect(split_ids.uniq.size).to eq(1)
      expect(split_ids.first).to be_present
    end

    it "stitches chunked user messages when passing conversation to AI runner" do
      room.messages.create!(
        role: AiConstants::ChatRole::USER,
        content: "Part 1 of question.",
        metadata: { "split_id" => "split-xyz", "chunk_index" => 0, "total_chunks" => 2 }
      )
      chunk2 = room.messages.create!(
        role: AiConstants::ChatRole::USER,
        content: "Part 2 of question.",
        ai_profile: profile,
        ai_status: Chat::Message::STATUSES[:queued],
        metadata: { "split_id" => "split-xyz", "chunk_index" => 1, "total_chunks" => 2 }
      )

      fake_response = {
        "id" => "resp-789",
        "choices" => [ { "message" => { "content" => "Combined answer." } } ],
        "usage" => { "prompt_tokens" => 10, "completion_tokens" => 5, "total_tokens" => 15 }
      }

      expect(Ai::RunService).to receive(:execute_chat) do |args|
        user_msgs = args[:messages].select { |m| m[:role] == AiConstants::ChatRole::USER }
        expect(user_msgs.size).to eq(1)
        expect(user_msgs.first[:content]).to eq("Part 1 of question.\n\nPart 2 of question.")
        fake_response
      end

      described_class.process_ai_response!(chunk2.id)
    end
  end

  describe ".send_user_message!" do
    it "creates a user message without triggering AI processing" do
      message = described_class.send_user_message!(
        user: user,
        room: room,
        content: "Hello in direct chat"
      )

      expect(message).to be_persisted
      expect(message.role).to eq(AiConstants::ChatRole::USER)
      expect(message.content).to eq("Hello in direct chat")
      expect(message.ai_status).to be_nil
    end

    it "chunks long content into multiple messages sharing split_id" do
      long_msg = "Hello Direct " * 400
      messages = described_class.send_user_message!(
        user: user,
        room: room,
        content: long_msg
      )

      expect(messages).to be_an(Array)
      expect(messages.size).to be > 1
      split_ids = messages.map { |m| m.metadata[AiConstants::ChunkMetadata::SPLIT_ID] }
      expect(split_ids.uniq.size).to eq(1)
    end
  end

  describe ".clear_history!" do
    it "clears all messages from room" do
      create_list(:chat_message, 3, room: room)
      expect { described_class.clear_history!(room) }.to change(room.messages, :count).from(3).to(0)
    end
  end

  describe ".server_note_context_for" do
    it "recalls matching atom memory via Ai::MemoryRetriever in TOON even when client_context is present" do
      user.atoms.create!(
        title: "Hysan Q1 Partnership",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        keywords: [ "Hysan", "budget" ],
        entities: { "organizations" => [ "Hysan" ], "people" => [ "Rex" ] },
        summary_blocks: [ { "type" => "summary", "text" => "Approved USD 50k pilot for Hysan." } ]
      )
      msg = create(:chat_message, room: room, role: AiConstants::ChatRole::USER, content: "What did we agree with Hysan?")

      context = described_class.send(:server_note_context_for, msg, client_context: "Some client note snippet")

      expect(context).to include("```toon")
      expect(context).to include("Hysan Q1 Partnership")
    end

    it "strips leaked internal field tokens, fake links, and unverified IDs while preserving real kept deep links" do
      kept_atom = user.atoms.create!(title: "HJ Note", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED)
      kept_space = user.categories.create!(name: "Work Space", slug: "work-space")
      kept_contact = user.contacts.create!(display_name: "Harris", email: "harris@example.com")
      discarded_atom = user.atoms.create!(title: "Old Note", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED)
      discarded_atom.discard!
      msg = create(:chat_message, room: room, role: AiConstants::ChatRole::USER, content: "Check HJ")
      raw = <<~TEXT
        Here is what I found (memory_stats):
        - [HJ Note](/atoms/#{kept_atom.id}) on [2026-12-09](2026-12-09) (2026-12-09T16:24:39Z)
        - `[Space Link](spaces/#{kept_space.id})` and [Person](contact/#{kept_contact.id})
        - [App Scheme](atomicos://atoms/#{kept_atom.id})
        - [Sprint Review](<atomicos://atoms/#{kept_atom.id}>) and [Harris](`contacts/#{kept_contact.id}`)
        - [Weekly Meeting\n\nMee](/atoms/#{kept_atom.id}) and [Template](/atoms/<id>)
        - [Discarded Note](/atoms/#{discarded_atom.id}) and [Fake Slug](/atoms/ai-video-production-workflow)
        - [Broken Link](2026-12-09)
        - Source note (#{kept_atom.id})
      TEXT

      result = { "model" => "gemini-3.5-flash-lite", "usage" => {} }
      assistant = described_class.send(:persist_response!, msg, raw, result)

      expect(assistant.content).to include("[HJ Note](/atoms/#{kept_atom.id})")
      expect(assistant.content).to include("[Space Link](/spaces/#{kept_space.id})")
      expect(assistant.content).to include("[Person](/contacts/#{kept_contact.id})")
      expect(assistant.content).to include("[App Scheme](atomicos://atoms/#{kept_atom.id})")
      expect(assistant.content).to include("[Sprint Review](atomicos://atoms/#{kept_atom.id})")
      expect(assistant.content).to include("[Harris](/contacts/#{kept_contact.id})")
      expect(assistant.content).to include("[Weekly Meeting Mee](/atoms/#{kept_atom.id})")
      expect(assistant.content).not_to include("\\n\\nMee")
      expect(assistant.content).not_to include("/atoms/<id>")
      expect(assistant.content).to include("Template")
      expect(assistant.content).not_to include(discarded_atom.id)
      expect(assistant.content).to include("Discarded Note")
      expect(assistant.content).not_to include("/atoms/ai-video-production-workflow")
      expect(assistant.content).to include("Fake Slug")
      expect(assistant.content).not_to include("`[Space Link]")
      expect(assistant.content).not_to include("](2026-12-09)")
      expect(assistant.content).to include("2026-12-09")
      expect(assistant.content).to include("Broken Link")
      expect(assistant.content).not_to include("(memory_stats)")
      expect(assistant.content).not_to include("2026-12-09T16:24:39Z")
      expect(assistant.content).not_to include("(#{kept_atom.id})")
    end
  end

  describe "MMI locale injection" do
    it "persists requested locale and injects Burmese MMI directive into conversation_for" do
      result = described_class.queue_ai_response!(
        user: user,
        room: room,
        content: "What did I miss?",
        locale: "my"
      )

      expect(result.message.metadata["locale"]).to eq("my")
      payload = described_class.send(:conversation_for, result.message)
      system_msg = payload.find { |entry| entry[:role] == AiConstants::ChatRole::SYSTEM }
      expect(system_msg[:content]).to include("Burmese (Myanmar language)", "Mixed-Multilingual Intelligence (MMI)")
    end

    it "passes live calendar_snapshot transiently via job arguments without persisting to metadata" do
      snapshot = {
        connected: true,
        horizon_days: 180,
        window_start: "2026-12-18T00:00:00Z",
        window_end: "2027-06-16T23:59:59Z",
        events: [
          {
            title: "Nova Sprint Planning",
            starts_at: (Time.current + 2.hours).utc.iso8601,
            ends_at: (Time.current + 3.hours).utc.iso8601,
            all_day: false
          }
        ]
      }

      result = described_class.queue_ai_response!(
        user: user,
        room: room,
        content: "When is my next Nova meeting?",
        calendar_snapshot: snapshot
      )

      expect(result.message.metadata).not_to have_key("calendar_snapshot")
      expect(Chat::ProcessMessageJob).to have_been_enqueued.with(
        result.message.id,
        calendar_snapshot: hash_including("connected" => true, "horizon_days" => 180)
      )

      captured_messages = nil
      allow(Ai::RunService).to receive(:execute_chat) do |args|
        captured_messages = args[:messages]
        {
          "id" => "resp-cal",
          "choices" => [ { "message" => { "content" => "Nova Sprint Planning is coming up." } } ],
          "usage" => { "prompt_tokens" => 10, "completion_tokens" => 8, "total_tokens" => 18 }
        }
      end

      described_class.process_ai_response!(
        result.message.id,
        calendar_snapshot: Ai::CalendarRetriever.normalize_snapshot(snapshot)
      )

      system_msg = captured_messages.find { |entry| entry[:role] == AiConstants::ChatRole::SYSTEM }
      expect(system_msg[:content]).to include("Nova Sprint Planning")
      expect(system_msg[:content]).to include("calendar_status: connected")
    end
  end
end
