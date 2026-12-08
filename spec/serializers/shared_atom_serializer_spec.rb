# frozen_string_literal: true

require "rails_helper"

RSpec.describe SharedAtomSerializer do
  it "serializes only the public allowlist and excludes private owner/transcript fields" do
    user = create(:user, email: "secret_user@example.com")
    atom = user.atoms.create!(
      title: "Design Critique",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      duration_secs: 300,
      note: "Private scratchpad note",
      summary_blocks: [ { "type" => "summary", "text" => "Approved color tokens." } ],
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "Private dialogue" } ],
      keywords: %w[design ui],
      entities: { "people" => [ "Rex" ] },
      metadata: {
        "reminders" => [
          { "id" => "r1", "title" => "Share slides", "kind" => "task", "completed" => false }
        ],
        "failure_reason" => "internal error detail"
      },
      share_token: "tok_public_safe",
      shared_at: Time.current
    )

    attrs = described_class.record_attributes(atom).deep_stringify_keys

    expect(attrs).to include(
      "title" => "Design Critique",
      "source" => AtomConstants::Source::MEETING,
      "duration_secs" => 300,
      "summary_blocks" => [ { "type" => "summary", "text" => "Approved color tokens." } ],
      "keywords" => %w[design ui],
      "reminders" => [ { "id" => "r1", "title" => "Share slides", "kind" => "task", "status" => AtomConstants::ReminderStatus::CONFIRMED, "completed" => false } ]
    )
    expect(attrs["shared_at"]).to be_present

    %w[user_id share_token metadata note transcript_segments entities category_id].each do |forbidden_key|
      expect(attrs).not_to have_key(forbidden_key)
    end
  end
end
