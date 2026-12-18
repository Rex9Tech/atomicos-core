# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::MemoryRetriever do
  let(:user) { create(:user) }

  describe ".build_toon_context" do
    it "returns nil when user is nil or has no atoms" do
      expect(described_class.build_toon_context(user: nil, query: "ManU")).to be_nil
      expect(described_class.build_toon_context(user: user, query: "ManU")).to be_nil
    end

    it "retrieves matching atoms by keyword/search_vector and encodes strictly as a TOON block" do
      atom = Atom.create!(
        user: user,
        title: "Football Sync",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        summary_blocks: [ { "type" => "markdown", "content" => "ManU lost again despite strong midfield." } ],
        keywords: [ "ManU", "football" ],
        entities: { "people" => [ "Rex" ], "teams" => [ "ManU" ] }
      )

      allow(Ai::ToonService).to receive(:encode).and_call_original

      context = described_class.build_toon_context(user: user, query: "What did we say about ManU?", atom_id: atom.id)

      expect(Ai::ToonService).to have_received(:encode)
      expect(context).to include("```toon")
      expect(context).to include("Football Sync")
    end

    it "extracts matching transcript slices from preloaded transcripts without N+1 queries" do
      atom = Atom.create!(
        user: user,
        title: "Architecture Deep Dive",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED
      )
      rec = user.recordings.create!(title: "Architecture Recording", atom: atom, status: RecordingConstants::Status::COMPLETED)
      rec.transcripts.create!(atom: atom, sequence_index: 1, text: "Garage S3 storage handles media buckets reliably.")
      rec.transcripts.create!(atom: atom, sequence_index: 0, text: "Welcome everyone to the call.")

      expect(Recording::Transcript).not_to receive(:exists?)
      context = described_class.build_toon_context(user: user, query: "storage", atom_id: atom.id)

      expect(context).to include("Garage S3 storage handles media buckets reliably.")
    end

    it "tokenizes Burmese Unicode words with combining marks intact for topic recall" do
      atom = Atom.create!(
        user: user,
        title: "စျေးကွက် မဟာဗျူဟာ အစည်းအဝေး",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        summary_blocks: [ { "type" => "summary", "text" => "မဟာဗျူဟာ အသစ်ကို သဘောတူခဲ့သည်။" } ]
      )

      context = described_class.build_toon_context(user: user, query: "မဟာဗျူဟာ")

      expect(context).to include("စျေးကွက် မဟာဗျူဟာ အစည်းအဝေး")
      expect(context).to include(atom.id)
    end

    it "searches globally across neurons, filters by last month date range, and reports exact matching counts" do
      engineering = user.categories.create!(name: "Engineering")
      sales = user.categories.create!(name: "Sales")
      last_month = Time.current.prev_month.change(day: 12, hour: 10)
      this_month = Time.current.change(day: 2, hour: 10)

      guts_oct_one = Atom.create!(
        user: user,
        category: engineering,
        title: "API Sync with Guts",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        meeting_started_at: last_month,
        summary_blocks: [ { "type" => "summary", "text" => "Guts approved webhook retries." } ],
        entities: { "people" => [ "Guts" ] }
      )
      guts_oct_two = Atom.create!(
        user: user,
        category: sales,
        title: "Pricing Review",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        meeting_started_at: last_month + 2.days,
        transcript_segments: [ { "speaker" => "Guts", "text" => "Let us lock annual billing." } ]
      )
      Atom.create!(
        user: user,
        category: engineering,
        title: "Sync with Guts Today",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        meeting_started_at: this_month,
        entities: { "people" => [ "Guts" ] }
      )

      context = described_class.build_toon_context(
        user: user,
        query: "How many meetings did I have with Guts last month?"
      )

      expect(context).to include("matching: 2")
      expect(context).to include("/atoms/#{guts_oct_one.id}")
      expect(context).to include("/atoms/#{guts_oct_two.id}")
      expect(context).not_to include("memory_stats")
      expect(context).not_to include("memory_scope")
      expect(context).not_to include("Sync with Guts Today")
    end

    it "treats General Space rooms as full workspace scope across all Spaces and formats dates in user timezone" do
      general = user.general_category || user.categories.create!(name: "General", slug: "general")
      engineering = user.categories.create!(name: "Engineering")
      general_room = create(:chat_room, user: user, category: general, title: "General Chat")

      meeting_time = Time.utc(2026, 12, 9, 16, 24, 39)
      atom = Atom.create!(
        user: user,
        category: engineering,
        title: "HJ Hangout",
        source: AtomConstants::Source::NOTE,
        status: AtomConstants::Status::COMPLETED,
        meeting_started_at: meeting_time,
        note: "HJ had the most fun."
      )

      context = described_class.build_toon_context(
        user: user,
        query: "Do you know about HJ?",
        room: general_room,
        timezone: "Asia/Bangkok"
      )

      expect(context).to include("scope: workspace")
      expect(context).to include("/atoms/#{atom.id}")
      expect(context).to include("/spaces/#{engineering.id}")
      expect(context).to include("Dec 9, 2026, 11:24 PM")
      expect(context).not_to include("2026-12-09T16:24:39Z")
    end

    it "matches meetings by verified participant email and displays resolved participant names" do
      atom = Atom.create!(
        user: user,
        title: "Architecture Alignment",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED
      )
      Contacts::SyncService.attach_to_atom!(
        atom: atom,
        contacts: [ { email: "guts@berserk.io", name: "Guts", rsvp_status: "accepted" } ]
      )

      context = described_class.build_toon_context(
        user: user,
        query: "What did we discuss with guts@berserk.io?"
      )

      expect(context).to include(atom.id)
      expect(context).to include("Guts (guts@berserk.io)")
    end

    it "searches full workspace across all Spaces even when a Space has 15+ local atoms" do
      general = user.general_category || user.categories.create!(name: "General", slug: "general")
      hj = user.categories.create!(name: "HJ")
      hj_room = create(:chat_room, user: user, category: hj, title: "HJ Space Chat")

      16.times do |idx|
        Atom.create!(
          user: user,
          category: hj,
          title: "HJ Routine Note #{idx + 1}",
          source: AtomConstants::Source::NOTE,
          status: AtomConstants::Status::COMPLETED,
          note: "Routine sprint update #{idx + 1}."
        )
      end

      general_atom = Atom.create!(
        user: user,
        category: general,
        title: "Company Schedule Update",
        source: AtomConstants::Source::NOTE,
        status: AtomConstants::Status::COMPLETED,
        note: "Friday all-hands schedule moved to 3 PM."
      )

      context = described_class.build_toon_context(
        user: user,
        query: "What schedule updates do we have?",
        room: hj_room
      )

      expect(context).to include("scope: workspace")
      expect(context).to include("/atoms/#{general_atom.id}")
    end

    it "recalls and serializes extracted text from attached documents and images" do
      atom = Atom.create!(
        user: user,
        title: "QA Planning Sync",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED
      )
      atom.assets.create!(
        name: "qa_plan.pdf",
        title: "AtomicOS QA Plan",
        type: AssetConstants::AssetType::ATTACHMENT,
        format: AssetConstants::AssetFormat::DOC,
        extension: "pdf",
        storage_key: "uploads/qa_plan.pdf",
        url: "https://storage.example.com/qa_plan.pdf",
        extracted_text: "Milestone gate: verify multi-speaker diarization and offline queue before launch."
      )

      context = described_class.build_toon_context(
        user: user,
        query: "What does the QA plan say about diarization?"
      )

      expect(context).to include("/atoms/#{atom.id}")
      expect(context).to include("AtomicOS QA Plan")
      expect(context).to include("verify multi-speaker diarization")
    end

    it "parses Burmese date expressions and falls back cross-lingually when Burmese queries target English meetings" do
      yesterday_meeting = Atom.create!(
        user: user,
        title: "Q4 Sprint Roadmap Alignment",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        meeting_started_at: 1.day.ago,
        summary_blocks: [ { "type" => "summary", "text" => "Approved release gate for December." } ]
      )
      old_meeting = Atom.create!(
        user: user,
        title: "Old Kickoff",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        meeting_started_at: 10.days.ago,
        summary_blocks: [ { "type" => "summary", "text" => "Initial brainstorm." } ]
      )

      context = described_class.build_toon_context(
        user: user,
        query: "မနေ့က ဆွေးနွေးခဲ့တဲ့ အချက်တွေ ပြောပြပါ"
      )

      expect(context).to include("/atoms/#{yesterday_meeting.id}")
      expect(context).not_to include("/atoms/#{old_meeting.id}")
    end

    it "returns matching 0 for pure-English unmatched keywords without date range, while still surfacing cross-lingual Burmese queries" do
      Atom.create!(
        user: user,
        title: "Product Sync",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        summary_blocks: [ { "type" => "summary", "text" => "Reviewed release blockers." } ]
      )

      unmatched_english = described_class.build_toon_context(
        user: user,
        query: "How many meetings did I have with Batman?"
      )
      expect(unmatched_english).to include("matching: 0")
      expect(unmatched_english).to include("shown: 0")

      burmese_query = described_class.build_toon_context(
        user: user,
        query: "ကုန်ပစ္စည်း အစီအစဉ်"
      )
      expect(burmese_query).to include("Product Sync")
      expect(burmese_query).to include("matching: 0")
    end

    it "resolves fixed UTC offsets (+07:00 / +06:30), Burmese tonight, and keeps old tomorrow-notes out of tomorrow recall" do
      travel_to Time.utc(2026, 12, 18, 11, 27, 0) do
        old_atom = Atom.create!(
          user: user,
          title: "Last Week Meeting",
          summary_blocks: [ { "type" => "summary", "text" => "We will hold tomorrow's meeting at 10 PM." } ],
          source: AtomConstants::Source::MEETING,
          status: AtomConstants::Status::COMPLETED,
          created_at: Time.utc(2026, 12, 11, 5, 0)
        )
        tomorrow_atom = Atom.create!(
          user: user,
          title: "Saturday Sync",
          summary_blocks: [ { "type" => "summary", "text" => "Agenda finalized." } ],
          source: AtomConstants::Source::MEETING,
          status: AtomConstants::Status::COMPLETED,
          created_at: Time.utc(2026, 12, 19, 3, 0)
        )

        tonight_range = described_class.extract_date_range(
          "ဒီည meeting ဘယ်နှခု ကျန်သေးလဲ",
          reference_time: Time.current,
          timezone: "+07:00"
        )
        expect(tonight_range.begin).to eq(Time.utc(2026, 12, 17, 17, 0))
        expect(tonight_range.end).to be_within(1.second).of(Time.utc(2026, 12, 18, 16, 59, 59))

        yangon_range = described_class.extract_date_range(
          "today",
          reference_time: Time.current,
          timezone: "+06:30"
        )
        expect(yangon_range.begin).to eq(Time.utc(2026, 12, 17, 17, 30))

        tomorrow_toon = described_class.build_toon_context(
          user: user,
          query: "What is my tomorrow meeting?",
          timezone: "+07:00"
        )
        expect(tomorrow_toon).to include("Saturday Sync")
        expect(tomorrow_toon).not_to include("Last Week Meeting")
        expect(old_atom.id).not_to eq(tomorrow_atom.id)
      end
    end
  end
end
