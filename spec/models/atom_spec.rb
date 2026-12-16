# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atom, type: :model do
  let(:user) { create(:user) }

  describe "associations and validations" do
    it "belongs to user and optional category/room and validates source & status" do
      category = user.categories.create!(name: "Board")
      atom = user.atoms.create!(
        title: "Q4 Strategy",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        category: category
      )

      expect(atom).to be_valid
      expect(atom.category).to eq(category)

      invalid = user.atoms.new(title: "Bad", source: "unknown", status: AtomConstants::Status::DRAFT)
      expect(invalid).not_to be_valid
    end
  end

  describe "memory fields and scopes" do
    it "stores keywords, entities, and metadata reminders and scopes by category" do
      category = user.categories.create!(name: "Partners")
      started = 2.hours.ago.utc.change(usec: 0)
      ended = 1.hour.ago.utc.change(usec: 0)
      next_time = 2.days.from_now.utc.change(usec: 0)
      atom = user.atoms.create!(
        title: "Hysan Expansion",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        category: category,
        keywords: [ "Hysan", "budget" ],
        entities: { "people" => [ "Rex" ], "organizations" => [ "Hysan" ] },
        meeting_started_at: started,
        meeting_ended_at: ended,
        metadata: { "reminders" => [ { "id" => "rem_1", "title" => "Follow up", "due_at" => next_time.iso8601 } ] },
        note: "Approved phase 2",
        summary_blocks: [ { "type" => "markdown", "text" => "Confirmed Q1 launch." } ]
      )

      expect(atom.keywords).to eq([ "Hysan", "budget" ])
      expect(atom.entities).to eq("people" => [ "Rex" ], "organizations" => [ "Hysan" ])
      expect(atom.meeting_started_at.to_i).to eq(started.to_i)
      expect(atom.meeting_ended_at.to_i).to eq(ended.to_i)
      expect(atom.metadata).to be_a(Atom::Metadata)
      expect(atom.metadata.reminders.first["due_at"]).to eq(next_time.iso8601)
      expect(described_class.in_category(category.id)).to include(atom)
      expect(described_class.for_user(user).recent.first).to eq(atom)
    end

    it "rejects unrecognized Atom::Metadata keys cleanly" do
      atom = user.atoms.new(
        title: "Invalid Metadata",
        source: AtomConstants::Source::NOTE,
        status: AtomConstants::Status::DRAFT,
        metadata: { "unknown_legacy_key" => true }
      )

      expect(atom).not_to be_valid
      expect(atom.errors[:metadata]).to include("unrecognized metadata key 'unknown_legacy_key'")
    end

    it "validates metadata.smart_notes shape strictly as an array of strings" do
      valid_atom = user.atoms.new(
        title: "Valid Smart Notes",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        metadata: { "smart_notes" => [ "Budget $15k approved", "API launch May 12" ] }
      )
      expect(valid_atom).to be_valid

      non_array = user.atoms.new(
        title: "Bad Smart Notes Type",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        metadata: { "smart_notes" => "not an array" }
      )
      expect(non_array).not_to be_valid

      non_string = user.atoms.new(
        title: "Bad Smart Notes Entry",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        metadata: { "smart_notes" => [ 123 ] }
      )
      expect(non_string).not_to be_valid
    end

    it "auto-stamps Current.timezone into metadata on create without explicit metadata hash" do
      Current.set(timezone: "Asia/Yangon") do
        atom = user.atoms.create!(
          title: "Yangon Capture",
          source: AtomConstants::Source::MEETING,
          status: AtomConstants::Status::DRAFT
        )

        expect(atom.metadata.timezone).to eq("Asia/Yangon")
      end
    end
  end
end
