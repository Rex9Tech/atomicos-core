# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::PrepBriefService do
  let(:user) { create(:user) }

  it "finds matching prior atoms and synthesizes a concise prep brief" do
    atom = user.atoms.create!(
      title: "Acme Q2 Launch Review",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => "Agreed with Sarah on pricing tiers for Acme." } ],
      keywords: [ "acme", "pricing" ],
      entities: { "people" => [ "Sarah" ], "organizations" => [ "Acme" ] },
      metadata: {
        "reminders" => [
          { "id" => "rem_1", "title" => "Send revised quote to Sarah", "completed" => false }
        ]
      }
    )

    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(true)
    allow(Ai::RunService).to receive(:execute_prompt).and_return(
      {
        "choices" => [
          {
            "message" => {
              "content" => "```toon\nsummary: Picked up from Acme Q2 pricing discussion with Sarah.\nbullets[2]: \"Agreed on Q2 pricing tiers\",\"Pending: send revised quote to Sarah\"\n```"
            }
          }
        ]
      }
    )

    brief = described_class.generate(
      user: user,
      title: "Acme Launch Follow-up",
      contacts: [ "Sarah" ],
      locale: "en"
    )

    expect(brief[:has_history]).to be(true)
    expect(brief[:summary]).to include("Acme Q2 pricing")
    expect(brief[:bullets]).to eq([ "Agreed on Q2 pricing tiers", "Pending: send revised quote to Sarah" ])
    expect(brief[:open_actions].first[:title]).to eq("Send revised quote to Sarah")
    expect(brief[:related_atoms].first[:id]).to eq(atom.id)
    expect(Ai::RunService).to have_received(:execute_prompt).with(
      hash_including(profile_key: AiConstants::SlashPresetKey::EXEC_BRIEF)
    )
  end

  it "matches Burmese meeting titles without splitting combining marks" do
    atom = user.atoms.create!(
      title: "စျေးကွက် စီမံကိန်း ဆွေးနွေးပွဲ",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => "လာမည့်လ စီမံကိန်းအတွက် ဘတ်ဂျက် သတ်မှတ်ပြီးပါပြီ။" } ]
    )
    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)

    brief = described_class.generate(user: user, title: "စီမံကိန်း တိုးတက်မှု")

    expect(brief[:has_history]).to be(true)
    expect(brief[:related_atoms].map { |entry| entry[:id] }).to include(atom.id)
  end

  it "backfills deterministic rem_N reminder ids on legacy reminders without id" do
    atom = user.atoms.create!(
      title: "Acme Legacy Action Items",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          { "title" => "Done item", "completed" => true },
          { "title" => "Send final proposal", "completed" => false }
        ]
      }
    )
    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)

    brief = described_class.generate(user: user, title: "Acme Action Review")

    expect(brief[:related_atoms].map { |entry| entry[:id] }).to include(atom.id)
    expect(brief[:open_actions].first[:reminder_id]).to eq("rem_2")
  end

  it "returns empty history cleanly when no past atoms match" do
    brief = described_class.generate(user: user, title: "Brand New Onboarding Intro")

    expect(brief[:has_history]).to be(false)
    expect(brief[:bullets]).to eq([])
    expect(brief[:related_atoms]).to eq([])
  end

  it "strips markdown syntax and avoids repeating the atom title in fallback bullets" do
    user.atoms.create!(
      title: "Nova Transfer Pack Summary",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [
        {
          "type" => "summary",
          "text" => "### **Nova Transfer Pack Summary** * **Setup & Activation**: Create a dedicated ChatGPT Project."
        }
      ]
    )
    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)

    brief = described_class.generate(user: user, title: "Nova App meeting")

    expect(brief[:bullets].first).not_to include("###")
    expect(brief[:bullets].first).not_to include("**")
    expect(brief[:bullets].first).to eq("Nova Transfer Pack Summary: Setup & Activation: Create a dedicated ChatGPT Project.")
  end

  it "matches prior meetings by verified atom_contacts even when the meeting title is generic" do
    prior = user.atoms.create!(
      title: "Weekly Catchup",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => "Reviewed contract milestones." } ]
    )
    Contacts::SyncService.attach_to_atom!(
      atom: prior,
      contacts: [ { email: "guts@berserk.io", name: "Guts", rsvp_status: "accepted" } ]
    )
    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)

    brief = described_class.generate(
      user: user,
      title: "Quick Chat",
      contacts: [ "guts@berserk.io" ]
    )

    expect(brief[:has_history]).to be(true)
    expect(brief[:related_atoms].map { |entry| entry[:id] }).to include(prior.id)
  end

  it "keeps complete sentences and never truncates mid-word in deterministic fallback bullets" do
    user.atoms.create!(
      title: "Atomic Meeting",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      summary_blocks: [
        {
          "type" => "summary",
          "text" => "Participant: Harris representing Horizon Education and the Atomic US Application Development Team. Status Updated with full mobile test verification and clean rollout across both environments."
        }
      ]
    )
    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)

    brief = described_class.generate(user: user, title: "Atomic Meeting Follow-up")
    bullet = brief[:bullets].first

    expect(bullet).to include("Status Updated")
    expect(bullet).not_to end_with(" U...")
  end
end
