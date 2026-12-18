# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::CalendarRetriever do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }

  describe ".fetch" do
    let(:snapshot) do
      {
        "connected" => true,
        "horizon_days" => 180,
        "window_start" => "2026-12-17T17:00:00Z",
        "window_end" => "2027-06-16T16:59:59Z",
        "events" => [
          # Completed earlier today (10:00 - 11:00 +07:00 == 03:00 - 04:00 UTC)
          {
            "title" => "Yuwan business development meeting",
            "starts_at" => "2026-12-18T03:00:00Z",
            "ends_at" => "2026-12-18T04:00:00Z",
            "all_day" => false
          },
          # Currently in progress (18:00 - 19:00 +07:00 == 11:00 - 12:00 UTC)
          {
            "title" => "Design Check-In",
            "starts_at" => "2026-12-18T11:00:00Z",
            "ends_at" => "2026-12-18T12:00:00Z",
            "all_day" => false
          },
          # Upcoming tonight (19:30 - 20:30 +07:00 == 12:30 - 13:30 UTC)
          {
            "title" => "Friday weekly meeting",
            "starts_at" => "2026-12-18T12:30:00Z",
            "ends_at" => "2026-12-18T13:30:00Z",
            "all_day" => false
          },
          # Tomorrow morning (2026-12-19 09:00 - 10:00 +07:00 == 02:00 - 03:00 UTC)
          {
            "title" => "Saturday Sprint Demo",
            "starts_at" => "2026-12-19T02:00:00Z",
            "ends_at" => "2026-12-19T03:00:00Z",
            "all_day" => false
          },
          # 45 days in the future
          {
            "title" => "Nova App quarterly review",
            "starts_at" => "2027-02-01T03:00:00Z",
            "ends_at" => "2027-02-01T04:00:00Z",
            "all_day" => false,
            "contacts" => [ "Alex" ]
          },
          # 120 days in the future with attendee Harris
          {
            "title" => "Founder Architecture Sync",
            "starts_at" => "2027-04-17T08:00:00Z",
            "ends_at" => "2027-04-17T09:00:00Z",
            "all_day" => false,
            "contacts" => [ "Harris" ]
          }
        ]
      }
    end

    before do
      # 2026-12-18 11:27:00 UTC == 18:27 (6:27 PM) in +07:00
      travel_to Time.utc(2026, 12, 18, 11, 27, 0)

      Atom.create!(
        user: user,
        title: "Client Sync",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        metadata: {
          "reminders" => [
            {
              "id" => "rem_1",
              "title" => "Send investor update",
              "kind" => "task",
              "status" => "confirmed",
              "due_at" => "2026-12-18T14:00:00Z",
              "completed" => false
            }
          ]
        }
      )
    end

    after { travel_back }

    it "classifies completed, in_progress, and upcoming events for Burmese tonight queries" do
      toon = described_class.fetch(
        user: user,
        query: "ဒီည meeting ဘယ်နှခု ကျန်သေးလဲ",
        timezone: "+07:00",
        calendar_snapshot: snapshot
      )

      expect(toon).to include("calendar_status: connected")
      expect(toon).to include("next 180 days")
      expect(toon).to include("Yuwan business development meeting")
      expect(toon).to include("Design Check-In")
      expect(toon).to include("Friday weekly meeting")
      expect(toon).to include("Send investor update")
      expect(toon).not_to include("Saturday Sprint Demo")
      expect(toon).not_to include("Nova App quarterly review")
      expect(toon).to include("upcoming_count: 2")
      expect(toon).to include("in_progress_count: 1")
      expect(toon).to include("completed_count: 1")
    end

    it "scopes English and Burmese tomorrow queries exclusively to tomorrow" do
      english_toon = described_class.fetch(
        user: user,
        query: "What is my tomorrow meeting?",
        timezone: "+07:00",
        calendar_snapshot: snapshot
      )
      burmese_toon = described_class.fetch(
        user: user,
        query: "မနက်ဖြန် meeting ဘာရှိလဲ",
        timezone: "+07:00",
        calendar_snapshot: snapshot
      )

      expect(english_toon).to include("Saturday Sprint Demo")
      expect(english_toon).not_to include("Friday weekly meeting")
      expect(burmese_toon).to include("Saturday Sprint Demo")
      expect(burmese_toon).not_to include("Friday weekly meeting")
    end

    it "searches the full 180-day horizon for topic and attendee queries (45+ and 120+ days out)" do
      nova_toon = described_class.fetch(
        user: user,
        query: "When is my next Nova meeting?",
        timezone: "+07:00",
        calendar_snapshot: snapshot
      )
      harris_toon = described_class.fetch(
        user: user,
        query: "When is my next call with Harris?",
        timezone: "+07:00",
        calendar_snapshot: snapshot
      )

      expect(nova_toon).to include("Nova App quarterly review")
      expect(nova_toon).to include("Full 180-day calendar horizon")
      expect(nova_toon).not_to include("Friday weekly meeting")

      expect(harris_toon).to include("Founder Architecture Sync")
      expect(harris_toon).to include("Harris")
    end

    it "reports the checked 180-day calendar horizon when an unmatched topic query finds 0 events" do
      toon = described_class.fetch(
        user: user,
        query: "When is my next Mars launch meeting?",
        timezone: "+07:00",
        calendar_snapshot: snapshot
      )

      expect(toon).to include("calendar_status: connected")
      expect(toon).to include("Dec 18, 2026 to Jun 16, 2027 (next 180 days)")
      expect(toon).to include("total_in_window: 0")
    end

    it "scopes general schedule queries to today + next 7 days and excludes far-future events" do
      toon = described_class.fetch(
        user: user,
        query: "What meetings do I have coming up?",
        timezone: "+07:00",
        calendar_snapshot: snapshot
      )

      expect(toon).to include("Friday weekly meeting")
      expect(toon).to include("Saturday Sprint Demo")
      expect(toon).not_to include("Nova App quarterly review")
      expect(toon).not_to include("Founder Architecture Sync")
    end

    it "returns not_connected status while still surfacing active atom reminders when device calendar is disconnected" do
      toon = described_class.fetch(
        user: user,
        query: "What meetings do I have tonight?",
        timezone: "+07:00",
        calendar_snapshot: { "connected" => false }
      )

      expect(toon).to include("calendar_status: not_connected")
      expect(toon).to include("Send investor update")
    end

    it "returns nil when no calendar snapshot is provided and the user has no active reminders" do
      fresh_user = create(:user)
      expect(
        described_class.fetch(user: fresh_user, query: "today meetings", timezone: "+07:00", calendar_snapshot: nil)
      ).to be_nil
    end
  end
end
