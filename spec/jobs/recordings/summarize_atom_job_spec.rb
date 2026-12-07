# frozen_string_literal: true

require "rails_helper"

RSpec.describe Recordings::SummarizeAtomJob do
  let(:user) { create(:user) }

  it "summarizes transcript, stores keywords/entities/metadata reminders, and schedules push" do
    next_time = 3.hours.from_now.utc.change(sec: 0)
    expected_remind = next_time - 30.minutes
    atom = user.atoms.create!(
      title: "Live meeting",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::PROCESSING,
      metadata: { "timezone" => "+00:00" },
      transcript_segments: [ { "speaker" => "Rex", "text" => "Follow up on ManU campaign." } ]
    )

    summary_text = <<~SUMMARY
      **ManU Campaign Sync**
      - Agreed on timeline.

      ```toon
      reminders[1]{title,kind,date,time,window}:
        "Campaign sync",meeting,#{next_time.strftime('%Y-%m-%d')},#{next_time.strftime('%H:%M')},exact
      ```

      Keywords: ManU, campaign
      Entities: people: Rex | organizations: ManU
    SUMMARY
    allow(CreditsService).to receive(:sufficient_credits?).and_return(true)
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: summary_text })
    allow(Ai::Providers::Client).to receive(:text_from).and_return(summary_text)
    allow(SocketService::Client).to receive(:broadcast)
    allow(NotificationService::Center).to receive(:notify)

    expect do
      described_class.perform_now(atom.id, "Follow up on ManU campaign.", "en")
    end.to have_enqueued_job(Atoms::SendFollowUpPushJob).with(atom.id, "rem_1", expected_remind.to_i)

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.title).to eq("ManU Campaign Sync")
    expect(atom.keywords).to eq([ "ManU", "campaign" ])
    expect(atom.entities).to eq("people" => [ "Rex" ], "organizations" => [ "ManU" ])
    expect(atom.metadata["reminders"].first["title"]).to eq("Campaign sync")
    expect(atom.metadata["reminders"].first["due_at"]).to eq(next_time.iso8601)
    expect(SocketService::Client).not_to have_received(:broadcast)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        send_socket: true,
        send_push: true
      )
    )
  end
end
