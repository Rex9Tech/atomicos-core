# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::SummaryParser do
  it "extracts multiple TOON reminders (exact + fuzzy local-timezone windows) and strips trailers" do
    summary = <<~TEXT
      **Weekly Sync**
      - Shipped multi-reminder pipeline

      ```toon
      reminders[2]{title,kind,date,time,window}:
        "Sweep the floor",task,2026-12-07,,morning
        "Pick up children",task,2026-12-07,16:00,exact
      ```

      Keywords: ManU, tactics, Premier League
      Entities: people: Rex | organizations: ManU | projects: Tactics
    TEXT

    result = described_class.parse(summary, timezone: "+06:30", rng: Random.new(42))

    expect(result.text).to eq("**Weekly Sync**\n- Shipped multi-reminder pipeline")
    expect(result.title).to eq("Weekly Sync")
    expect(result.keywords).to eq([ "ManU", "tactics", "Premier League" ])
    expect(result.entities).to eq("people" => [ "Rex" ], "organizations" => [ "ManU" ], "projects" => [ "Tactics" ])
    expect(result.reminders.length).to eq(2)

    morning = result.reminders[0]
    expect(morning["id"]).to eq("rem_1")
    expect(morning["title"]).to eq("Sweep the floor")
    expect(morning["kind"]).to eq("task")
    expect(morning["window"]).to eq("morning")
    expect(morning["time"]).to be_nil
    expect(morning["timezone"]).to eq("+06:30")
    local_due = Time.iso8601(morning["due_at"]).getlocal("+06:30")
    expect(local_due.hour).to be_between(8, 9)
    expect(morning["remind_at"]).to eq(morning["due_at"])

    exact = result.reminders[1]
    expect(exact["id"]).to eq("rem_2")
    expect(exact["title"]).to eq("Pick up children")
    expect(exact["window"]).to eq("exact")
    expect(exact["time"]).to eq("16:00")
    expect(exact["due_at"]).to eq(Time.new(2026, 12, 7, 16, 0, 0, "+06:30").utc.iso8601)
    expect(exact["remind_at"]).to eq(Time.new(2026, 12, 7, 15, 45, 0, "+06:30").utc.iso8601)
  end

  it "applies user meeting lead minutes to exact meeting reminders and defaults missing time to morning" do
    summary = <<~TEXT
      **Partner Call**
      - Follow up next Tuesday

      ```toon
      reminders[2]{title,kind,date,time,window}:
        "Board sync",meeting,2026-12-08,17:00,exact
        "Evening walk",task,2026-12-08,,evening
      ```
    TEXT

    result = described_class.parse(
      summary,
      timezone: "+00:00",
      meeting_lead_minutes: 30,
      rng: Random.new(7)
    )

    meeting = result.reminders[0]
    expect(meeting["kind"]).to eq("meeting")
    expect(meeting["due_at"]).to eq(Time.utc(2026, 12, 8, 17, 0, 0).iso8601)
    expect(meeting["remind_at"]).to eq(Time.utc(2026, 12, 8, 16, 30, 0).iso8601)

    evening = result.reminders[1]
    expect(evening["window"]).to eq("evening")
    local_due = Time.iso8601(evening["due_at"]).utc
    expect(local_due).to be >= Time.utc(2026, 12, 8, 17, 30, 0)
    expect(local_due).to be < Time.utc(2026, 12, 8, 19, 30, 0)
  end

  it "returns empty reminders and untouched text when no trailer exists" do
    result = described_class.parse("Just a summary.")

    expect(result.reminders).to eq([])
    expect(result.text).to eq("Just a summary.")
  end

  it "resolves natural relative dates and compound window/clock phrases against reference_date" do
    # Reference: Sunday 2026-12-06
    summary = <<~TEXT
      **Home & Team Catch-ups**

      ```toon
      reminders[5]{title,kind,date,time,window}:
        "Sweep the floor",task,tomorrow morning,,
        "Partner review",meeting,next tuesday evening,,
        "Take medicine",task,tonight,,
        "Call courier",task,in 3 days,4:30 pm,
        "Team lunch",meeting,tomorrow,noon,
      ```
    TEXT

    result = described_class.parse(
      summary,
      timezone: "+06:30",
      reference_date: Date.new(2026, 12, 6),
      rng: Random.new(123)
    )

    expect(result.reminders.length).to eq(5)

    r1, r2, r3, r4, r5 = result.reminders

    expect(r1["date"]).to eq("2026-12-07")
    expect(r1["window"]).to eq("morning")
    expect(Time.iso8601(r1["due_at"]).getlocal("+06:30").hour).to be_between(8, 9)

    expect(r2["date"]).to eq("2026-12-08")
    expect(r2["window"]).to eq("evening")
    r2_local = Time.iso8601(r2["due_at"]).getlocal("+06:30")
    expect(r2_local).to be >= Time.new(2026, 12, 8, 17, 30, 0, "+06:30")
    expect(r2_local).to be < Time.new(2026, 12, 8, 19, 30, 0, "+06:30")

    expect(r3["date"]).to eq("2026-12-06")
    expect(r3["window"]).to eq("night")

    expect(r4["date"]).to eq("2026-12-09")
    expect(r4["window"]).to eq("exact")
    expect(r4["time"]).to eq("16:30")
    expect(r4["due_at"]).to eq(Time.new(2026, 12, 9, 16, 30, 0, "+06:30").utc.iso8601)

    expect(r5["date"]).to eq("2026-12-07")
    expect(r5["window"]).to eq("exact")
    expect(r5["time"]).to eq("12:00")
    expect(r5["remind_at"]).to eq(Time.new(2026, 12, 7, 11, 30, 0, "+06:30").utc.iso8601)
  end

  it "parses cross-language reminders with Myanmar digits, Burmese relative dates, and unfenced TOON blocks" do
    summary = <<~TEXT
      **Summary Title**
      Discussed tomorrow's budget review in Burmese.

      reminders[2]{title,kind,date,time,window}:
        "Budget sync with finance",အစည်းအဝေး,မနက်ဖြန်,၁၄:၃၀,exact
        "Call vendor",task,၂၀၂၆-၁၂-၀၉,,ညနေ
    TEXT

    result = described_class.parse(
      summary,
      timezone: "+06:30",
      reference_date: Date.new(2026, 12, 6),
      rng: Random.new(42)
    )

    expect(result.reminders.length).to eq(2)
    r1, r2 = result.reminders

    expect(r1["kind"]).to eq("meeting")
    expect(r1["date"]).to eq("2026-12-07")
    expect(r1["time"]).to eq("14:30")
    expect(r1["window"]).to eq("exact")
    expect(r1["due_at"]).to eq(Time.new(2026, 12, 7, 14, 30, 0, "+06:30").utc.iso8601)

    expect(r2["kind"]).to eq("task")
    expect(r2["date"]).to eq("2026-12-09")
    expect(r2["window"]).to eq("evening")
  end
end
