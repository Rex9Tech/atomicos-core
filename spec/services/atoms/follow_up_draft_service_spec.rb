# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::FollowUpDraftService do
  let(:user) { create(:user) }

  it "generates a subject and body from an atom via AI when credits are sufficient" do
    atom = user.atoms.create!(
      title: "Partner Kickoff",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => "Signed off on milestone 1 delivery." } ],
      note: "Confirm sandbox credentials",
      metadata: {
        "reminders" => [
          { "id" => "rem_1", "title" => "Share API keys", "completed" => false },
          {
            "id" => "rem_dismissed",
            "title" => "Ignore false alarm",
            "status" => AtomConstants::ReminderStatus::DISMISSED,
            "completed" => false
          }
        ]
      }
    )

    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(true)
    allow(Ai::RunService).to receive(:execute_prompt) do |**args|
      expect(args[:profile_key]).to eq(AiConstants::SlashPresetKey::FOLLOW_UP)
      expect(args[:user_content]).to include("Share API keys")
      expect(args[:user_content]).not_to include("Ignore false alarm")
      {
        "choices" => [
          {
            "message" => {
              "content" => "```toon\nsubject: Follow-up: Partner Kickoff next steps\nbody: \"Hi team,\\n\\nThanks for joining Partner Kickoff. We will share API keys today.\"\n```"
            }
          }
        ]
      }
    end

    draft = described_class.generate(user: user, atom: atom, locale: "en")

    expect(draft[:subject]).to eq("Follow-up: Partner Kickoff next steps")
    expect(draft[:body]).to include("We will share API keys today.")
  end

  it "falls back to deterministic follow-up draft when credits are insufficient" do
    atom = user.atoms.create!(
      title: "Budget Review",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => "Approved $40k marketing cap." } ],
      metadata: {
        "reminders" => [
          { "id" => "rem_1", "title" => "Send final sheet", "completed" => false },
          {
            "id" => "rem_dismissed",
            "title" => "False alarm item",
            "status" => AtomConstants::ReminderStatus::DISMISSED,
            "completed" => false
          }
        ]
      }
    )

    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)

    draft = described_class.generate(user: user, atom: atom)

    expect(draft[:subject]).to eq("Follow-up: Budget Review")
    expect(draft[:body]).to include("Approved $40k marketing cap.")
    expect(draft[:body]).to include("Send final sheet")
    expect(draft[:body]).not_to include("False alarm item")
  end
end
