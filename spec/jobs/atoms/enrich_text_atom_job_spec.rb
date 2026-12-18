# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::EnrichTextAtomJob do
  let(:user) { create(:user, credits: 50) }

  it "enriches note atoms with proposed reminders and smart notes while preserving user summary" do
    atom = user.atoms.create!(
      title: "Team sync tonight at 8 PM",
      source: AtomConstants::Source::NOTE,
      note: "Need to prepare deck for team sync tonight at 8 PM",
      status: AtomConstants::Status::PROCESSING,
      metadata: Atom::Metadata.new(
        timezone: "Asia/Yangon",
        reminders: [
          {
            "id" => SecureRandom.uuid,
            "title" => "Prepare deck",
            "kind" => AtomConstants::ReminderKind::TASK,
            "status" => AtomConstants::ReminderStatus::PROPOSED,
            "completed" => false
          }
        ]
      )
    )

    ai_response = <<~MARKDOWN
      # Team Sync Preparation

      Preparation checklist for tonight's team sync at 8 PM.

      ```toon
      smart_notes[1]:
        Prepare deck for 8 PM team sync
      reminders[2]{title,kind,date,time,window}:
        Prepare deck,task,#{Date.current.iso8601},19:00,evening
        Team sync,meeting,#{Date.current.iso8601},20:00,night
      ```

      Keywords: deck, sync
    MARKDOWN

    allow(Ai::RunService).to receive(:execute_summarize).and_return(
      AiConstants::ResponseKeys::CHOICES => [
        {
          AiConstants::ResponseKeys::MESSAGE => {
            AiConstants::ResponseKeys::CONTENT => ai_response
          }
        }
      ]
    )
    allow(SocketService::Client).to receive(:broadcast)
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "en")

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.summary_blocks.first["text"]).to include("Preparation checklist")
    expect(atom.metadata.smart_notes).to eq([ "Prepare deck for 8 PM team sync" ])
    expect(atom.metadata.reminders.size).to eq(2)
    expect(atom.metadata.reminders.first["due_at"]).to be_present
    expect(atom.metadata.reminders.all? { |r| r["status"] == AtomConstants::ReminderStatus::PROPOSED }).to be(true)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Note ready - 2 reminders to confirm",
        data: hash_including(proposed_reminders_count: 2),
        send_push: true,
        send_socket: true
      )
    )
  end

  it "broadcasts silent update without push notification when enriched note has no proposed reminders" do
    atom = user.atoms.create!(
      title: "Architecture thoughts",
      source: AtomConstants::Source::NOTE,
      note: "Keep voice bar animation smooth at 60fps.",
      status: AtomConstants::Status::PROCESSING
    )

    ai_response = <<~MARKDOWN
      # Architecture Notes

      - Maintain smooth 60fps voice bar waveform rendering.

      Keywords: animation, voice
    MARKDOWN

    allow(Ai::RunService).to receive(:execute_summarize).and_return(
      AiConstants::ResponseKeys::CHOICES => [
        {
          AiConstants::ResponseKeys::MESSAGE => {
            AiConstants::ResponseKeys::CONTENT => ai_response
          }
        }
      ]
    )
    allow(SocketService::Client).to receive(:broadcast)
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "en")

    expect(NotificationService::Center).not_to have_received(:notify)
    expect(SocketService::Client).to have_received(:broadcast).with(
      hash_including(
        user_id: user.id,
        data: hash_including(type: NotificationConstants::NotificationType::ATOM_UPDATED, atom_id: atom.id, silent: true)
      )
    )
  end
end
