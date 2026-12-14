# frozen_string_literal: true

require "rails_helper"

RSpec.describe Recordings::SummarizeFallbackJob do
  let(:user) { create(:user) }

  it "clears stale diarization flag and enqueues SummarizeAtomJob when audio never landed" do
    atom = user.atoms.create!(
      title: "Live meeting",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      metadata: { "diarization_queued" => true },
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "Important budget call." } ]
    )

    expect do
      described_class.perform_now(atom.id, "en")
    end.to have_enqueued_job(Recordings::SummarizeAtomJob).with(atom.id, nil, "en")

    expect(atom.reload.metadata.diarization_queued).to be(false)
  end

  it "is a no-op when an undiarized non-attachment audio asset already exists" do
    atom = user.atoms.create!(
      title: "Live meeting",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      metadata: { "diarization_queued" => true },
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "Important budget call." } ]
    )
    create(
      :asset,
      creator: user,
      assetable: atom,
      type: AssetConstants::AssetType::GENERAL,
      format: AssetConstants::AssetFormat::AUDIO,
      storage_key: "audio/meeting.wav",
      url: "https://storage.example.com/meeting.wav",
      name: "meeting.wav"
    )

    expect do
      described_class.perform_now(atom.id, "en")
    end.not_to have_enqueued_job(Recordings::SummarizeAtomJob)
  end
end
