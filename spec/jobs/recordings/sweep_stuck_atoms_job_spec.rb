# frozen_string_literal: true

require "rails_helper"

RSpec.describe Recordings::SweepStuckAtomsJob do
  let(:user) { create(:user) }

  it "recovers stranded completed recordings with transcripts and skips recent processing atoms" do
    stuck = user.atoms.create!(
      title: "Yesterday Meeting",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      metadata: { "diarization_queued" => true },
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "We finalized Q4 hiring." } ],
      updated_at: 20.minutes.ago
    )
    fresh = user.atoms.create!(
      title: "Active Upload",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      metadata: { "diarization_queued" => true },
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "Uploading now." } ],
      updated_at: 30.seconds.ago
    )
    with_summary = user.atoms.create!(
      title: "Already Summarized",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => "Done." } ],
      updated_at: 20.minutes.ago
    )

    allow(NotificationService::Center).to receive(:notify)

    expect do
      described_class.perform_now
    end.to have_enqueued_job(Recordings::SummarizeAtomJob).with(stuck.id, nil)

    expect(stuck.reload.metadata.diarization_queued).to be(false)
    expect(fresh.reload.metadata.diarization_queued).to be(true)
    expect(with_summary.reload.status).to eq(AtomConstants::Status::COMPLETED)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        operation_id: "atom_summary:#{with_summary.id}",
        send_socket: true,
        send_push: true
      )
    )
  end
end
