# frozen_string_literal: true

require "rails_helper"

RSpec.describe Recordings::SummarizeAtomJob do
  let(:user) { create(:user) }

  it "summarizes transcript and stores keywords/entities/proposed metadata reminders without auto-scheduling pushes" do
    next_time = 3.hours.from_now.utc.change(sec: 0)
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
    end.not_to have_enqueued_job(Atoms::SendReminderPushJob)

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.title).to eq("ManU Campaign Sync")
    expect(atom.keywords).to eq([ "ManU", "campaign" ])
    expect(atom.entities).to eq("people" => [ "Rex" ], "organizations" => [ "ManU" ])
    expect(atom.metadata["reminders"].first["title"]).to eq("Campaign sync")
    expect(atom.metadata["reminders"].first["status"]).to eq(AtomConstants::ReminderStatus::PROPOSED)
    expect(atom.metadata["reminders"].first["due_at"]).to eq(next_time.iso8601)
    expect(SocketService::Client).not_to have_received(:broadcast)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Meeting ready - 1 reminder to confirm",
        push_title: "Meeting ready - 1 reminder to confirm",
        push_body: 'We found a reminder in "ManU Campaign Sync": "Campaign sync". Tap to confirm and add it to your schedule.',
        data: hash_including(proposed_reminders_count: 1),
        send_socket: true,
        send_push: true
      )
    )
  end

  it "sends standard ready notification when meeting has no proposed reminders" do
    atom = user.atoms.create!(
      title: "Quick Catchup",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::PROCESSING,
      transcript_segments: [ { "speaker" => "Rex", "text" => "Quick team check-in." } ]
    )

    allow(CreditsService).to receive(:sufficient_credits?).and_return(true)
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**Team Catchup**\n- Checked progress." })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**Team Catchup**\n- Checked progress.")
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "Quick team check-in.", "en")

    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Meeting ready",
        push_title: "Meeting ready",
        push_body: '"Team Catchup" is ready to view or share.',
        send_socket: true,
        send_push: true
      )
    )
  end

  it "feeds speaker-labeled transcript segments to Ai::RunService when atom is already diarized" do
    atom = user.atoms.create!(
      title: "Design Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      metadata: { "diarized" => true },
      transcript_segments: [
        { "speaker" => "Rex", "text" => "We launch Friday." },
        { "speaker" => "Mina", "text" => "I will verify iOS build." }
      ]
    )

    allow(CreditsService).to receive(:sufficient_credits?).and_return(true)
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**Design Sync**\n- Launch Friday." })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**Design Sync**\n- Launch Friday.")
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, nil, "en")

    expect(Ai::RunService).to have_received(:execute_summarize).with(
      hash_including(text: "Rex: We launch Friday.\nMina: I will verify iOS build.")
    )
    expect(atom.reload.status).to eq(AtomConstants::Status::COMPLETED)
  end

  it "populates metadata.smart_notes without overwriting existing manual atom.note" do
    atom = user.atoms.create!(
      title: "Client Kickoff",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::PROCESSING,
      note: "My manual scratchpad",
      transcript_segments: [ { "speaker" => "Rex", "text" => "Launch target May 12, cap $20k." } ]
    )

    summary_text = <<~SUMMARY
      **Client Kickoff**
      - Confirmed May 12 launch and $20k budget cap.

      ```toon
      smart_notes[2]: "Launch target May 12","Cap $20k agreed"
      ```
    SUMMARY
    allow(CreditsService).to receive(:sufficient_credits?).and_return(true)
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: summary_text })
    allow(Ai::Providers::Client).to receive(:text_from).and_return(summary_text)
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "Launch target May 12, cap $20k.", "en")

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.note).to eq("My manual scratchpad")
    expect(atom.metadata.smart_notes).to eq([ "Launch target May 12", "Cap $20k agreed" ])
  end

  it "is a no-op when atom is missing, and marks completed idempotently when summary_blocks or blank transcript exist" do
    allow(SocketService::Client).to receive(:broadcast)
    expect { described_class.perform_now(SecureRandom.uuid) }.not_to raise_error

    summarized = user.atoms.create!(
      title: "Already Done",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      summary_blocks: [ { "type" => "summary", "text" => "Existing summary" } ]
    )
    described_class.perform_now(summarized.id)
    expect(summarized.reload.status).to eq(AtomConstants::Status::COMPLETED)

    empty_atom = user.atoms.create!(
      title: "Silent Clip",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING
    )
    described_class.perform_now(empty_atom.id, "  ")
    expect(empty_atom.reload.status).to eq(AtomConstants::Status::COMPLETED)
  end

  it "marks atom failed with insufficient_credits when credits are exhausted" do
    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)
    allow(NotificationService::Center).to receive(:notify)

    atom = user.atoms.create!(
      title: "No Credits Call",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "Important notes." } ]
    )

    described_class.perform_now(atom.id, "Important notes.")

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::FAILED)
    expect(atom.metadata.failure_reason).to eq("insufficient_credits")
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Not enough credits",
        operation_status: NotificationConstants::OperationStatus::FAILED,
        send_socket: true,
        send_push: true
      )
    )
  end

  it "tracks summarized_without_audio and allows forced re-summarization after late audio lands" do
    atom = user.atoms.create!(
      title: "Partial Opening",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "Opening sentence." } ]
    )

    allow(CreditsService).to receive(:sufficient_credits?).and_return(true)
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**First**\n- Partial." })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**First**\n- Partial.")
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, nil, "en")
    expect(atom.reload.metadata.summarized_without_audio).to be(true)

    atom.assets.create!(
      name: "recovered.m4a",
      title: "Voice Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "recordings/recovered.m4a",
      url: "https://storage.example.com/recovered.m4a"
    )
    atom.metadata.diarized = true
    atom.update!(
      metadata: atom.metadata,
      transcript_segments: [ { "speaker" => "Rex", "text" => "Full recovered recording." } ]
    )

    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**Full Meeting**\n- Complete." })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**Full Meeting**\n- Complete.")

    described_class.perform_now(atom.id, nil, "en", force: true)
    atom.reload
    expect(atom.title).to eq("Full Meeting")
    expect(atom.metadata.summarized_without_audio).to be(false)
  end

  it "preserves atom.metadata.locale when invoked with nil locale during recovery or retry" do
    atom = user.atoms.create!(
      title: "Myanmar Recovery Call",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      metadata: Atom::Metadata.new(locale: "my"),
      transcript_segments: [ { "speaker" => "Rex", "text" => "Sprint plan reviewed." } ]
    )

    allow(CreditsService).to receive(:sufficient_credits?).and_return(true)
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**အစီအစဉ်**\n- ပြီးစီးပါပြီ။" })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**အစီအစဉ်**\n- ပြီးစီးပါပြီ။")
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, nil, nil)

    expect(Ai::RunService).to have_received(:execute_summarize).with(
      hash_including(locale: "my")
    )
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "အစည်းအဝေး အသင့်ဖြစ်ပါပြီ"
      )
    )
  end
end
