# frozen_string_literal: true

require "rails_helper"

RSpec.describe AtomSerializer do
  let(:user) { create(:user) }

  it "serializes core fields alongside keywords, entities, and meeting timestamps" do
    started = 1.hour.ago.utc.change(usec: 0)
    ended = 10.minutes.ago.utc.change(usec: 0)
    next_time = 2.days.from_now.utc.change(usec: 0)
    atom = user.atoms.create!(
      title: "Weekly Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      keywords: [ "ManU", "roadmap" ],
      entities: { "people" => [ "Rex" ] },
      meeting_started_at: started,
      meeting_ended_at: ended,
      metadata: { "reminders" => [ { "id" => "rem_1", "title" => "Follow up", "due_at" => next_time.iso8601 } ] }
    )

    attrs = described_class.new(atom).serializable_hash[:data][:attributes]
    expect(attrs[:title]).to eq("Weekly Sync")
    expect(attrs[:keywords]).to eq([ "ManU", "roadmap" ])
    expect(attrs[:entities]).to eq("people" => [ "Rex" ])
    expect(attrs[:meeting_started_at]).to eq(started)
    expect(attrs[:meeting_ended_at]).to eq(ended)
    expect(attrs[:metadata]["reminders"].first["due_at"]).to eq(next_time.iso8601)
  end
end
