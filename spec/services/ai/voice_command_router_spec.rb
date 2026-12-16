# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::VoiceCommandRouter do
  let(:user) { create(:user) }

  before do
    AiConstants::SlashPresetKey::ALL.each do |key|
      create(:ai_profile, key: key, name: key.capitalize, enabled: true)
    end
  end

  describe ".strip_trigger" do
    it "strips trailing trigger phrases without mangling the command" do
      expect(described_class.strip_trigger("Open Harris space, atom go!")).to eq("Open Harris space")
      expect(described_class.strip_trigger("Start recording atomic os go")).to eq("Start recording")
    end
  end

  describe ".route" do
    it "routes navigation intents to exact in-app routes" do
      space = user.categories.create!(name: "Harris")
      contact = user.contacts.create!(display_name: "Katy Perry", email: "katy@example.com")
      atom = user.atoms.create!(
        title: "Football Strategy Sync",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED
      )

      rec_cmd = described_class.route(user: user, transcript: "Start recording atom go")
      expect(rec_cmd[:action]).to eq(AiConstants::VoiceCommandAction::START_RECORDING)
      expect(rec_cmd[:route]).to eq("/live-activity")

      rem_cmd = described_class.route(user: user, transcript: "Show my reminders")
      expect(rem_cmd[:action]).to eq(AiConstants::VoiceCommandAction::OPEN_REMINDERS)
      expect(rem_cmd[:route]).to eq("/agenda?tab=reminders")

      space_cmd = described_class.route(user: user, transcript: "Open Harris space")
      expect(space_cmd[:action]).to eq(AiConstants::VoiceCommandAction::OPEN_SPACE)
      expect(space_cmd[:target_id]).to eq(space.id)
      expect(space_cmd[:route]).to eq("/molecule?molecule_id=#{space.id}")

      atom_cmd = described_class.route(user: user, transcript: "Open football strategy meeting")
      expect(atom_cmd[:action]).to eq(AiConstants::VoiceCommandAction::OPEN_ATOM)
      expect(atom_cmd[:target_id]).to eq(atom.id)

      contact_cmd = described_class.route(user: user, transcript: "Open Katy")
      expect(contact_cmd[:action]).to eq(AiConstants::VoiceCommandAction::OPEN_CONTACT)
      expect(contact_cmd[:target_id]).to eq(contact.id)
    end

    it "never misroutes questions about meetings or people into navigation" do
      user.categories.create!(name: "Harris")
      cmd = described_class.route(
        user: user,
        transcript: "I'm going to the football meeting, what are the key briefs in past related meetings?"
      )

      expect(cmd[:action]).to eq(AiConstants::VoiceCommandAction::ASK)
      expect(cmd[:profile_key]).to eq(AiConstants::SlashPresetKey::ONE_ON_ONE)
    end

    it "infers the matching CEO AI profile for English and Burmese knowledge prompts" do
      summary_cmd = described_class.route(user: user, transcript: "Give me a summary of today's meetings")
      expect(summary_cmd[:action]).to eq(AiConstants::VoiceCommandAction::ASK)
      expect(summary_cmd[:profile_key]).to eq(AiConstants::SlashPresetKey::EXEC_BRIEF)

      followup_cmd = described_class.route(user: user, transcript: "Draft a follow up for Katy")
      expect(followup_cmd[:profile_key]).to eq(AiConstants::SlashPresetKey::FOLLOW_UP)

      decisions_cmd = described_class.route(user: user, transcript: "What decisions did we make?")
      expect(decisions_cmd[:profile_key]).to eq(AiConstants::SlashPresetKey::DECISIONS)

      burmese_cmd = described_class.route(user: user, transcript: "ဒီနေ့ အစည်းအဝေး အနှစ်ချုပ် ပေးပါ")
      expect(burmese_cmd[:action]).to eq(AiConstants::VoiceCommandAction::ASK)
      expect(burmese_cmd[:profile_key]).to eq(AiConstants::SlashPresetKey::EXEC_BRIEF)

      burmese_recording_ask = described_class.route(
        user: user,
        transcript: "မနေ့က အသံသွင်းထားတဲ့ အစည်းအဝေး အနှစ်ချုပ်ပေးပါ"
      )
      expect(burmese_recording_ask[:action]).to eq(AiConstants::VoiceCommandAction::ASK)
      expect(burmese_recording_ask[:profile_key]).to eq(AiConstants::SlashPresetKey::EXEC_BRIEF)

      burmese_schedule_ask = described_class.route(
        user: user,
        transcript: "မနက်ဖြန် အစီအစဉ် ဘာတွေရှိလဲ"
      )
      expect(burmese_schedule_ask[:action]).to eq(AiConstants::VoiceCommandAction::ASK)

      burmese_start_rec = described_class.route(user: user, transcript: "အသံသွင်း စတင်ပါ")
      expect(burmese_start_rec[:action]).to eq(AiConstants::VoiceCommandAction::START_RECORDING)

      burmese_open_rem = described_class.route(user: user, transcript: "သတိပေးချက် ဖွင့်ပါ")
      expect(burmese_open_rem[:action]).to eq(AiConstants::VoiceCommandAction::OPEN_REMINDERS)
    end
  end
end
