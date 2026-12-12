# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::DiarizeTranscriptJob do
  let(:user) { create(:user) }

  it "updates transcript_segments and marks metadata diarized for meeting atoms" do
    atom = user.atoms.create!(
      title: "Team Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      recording_status: AtomConstants::RecordingStatus::COMPLETED
    )
    asset = atom.assets.create!(
      name: "meeting.wav",
      title: "meeting.wav",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "recordings/meeting.wav",
      url: "https://storage.example.com/meeting.wav"
    )

    job = described_class.new
    allow(job).to receive(:download).with(asset.url).and_return("RIFFDATA".b)
    allow(SpeechService::Diarizer).to receive(:diarize_full_audio).and_return(
      [
        { speaker: "Rex", text: "Hello", start_s: 0.0, end_s: 1.0 },
        { speaker: "Burning Tiger", text: "Hi Rex", start_s: 1.1, end_s: 2.0 }
      ]
    )
    allow(SocketService::Client).to receive(:broadcast)

    job.perform(atom.id)

    atom.reload
    expect(atom.metadata["diarized"]).to be(true)
    expect(atom.participants_count).to eq(2)
    expect(atom.transcript_segments.map { |s| s["speaker"] }).to eq([ "Rex", "Burning Tiger" ])
  end

  it "chains into SummarizeAtomJob when summary_blocks is blank and falls back on missing audio" do
    pending_atom = user.atoms.create!(
      title: "Team Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      metadata: { "diarization_queued" => true }
    )
    asset = pending_atom.assets.create!(
      name: "meeting.wav",
      title: "Voice Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "recordings/meeting.wav",
      url: "https://storage.example.com/meeting2.wav"
    )

    job = described_class.new
    allow(job).to receive(:download).with(asset.url).and_return("RIFFDATA".b)
    allow(SpeechService::Diarizer).to receive(:diarize_full_audio).and_return(
      [ { speaker: "Rex", text: "Ship tomorrow", start_s: 0.0, end_s: 1.5 } ]
    )

    expect do
      job.perform(pending_atom.id, "en")
    end.to have_enqueued_job(Recordings::SummarizeAtomJob).with(pending_atom.id, nil, "en")

    expect(pending_atom.reload.metadata["diarized"]).to be(true)
    expect(pending_atom.metadata["diarization_queued"]).to be(false)

    no_audio_atom = user.atoms.create!(
      title: "Live Note",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      metadata: { "diarization_queued" => true }
    )

    expect do
      described_class.new.perform(no_audio_atom.id, "my")
    end.to have_enqueued_job(Recordings::SummarizeAtomJob).with(no_audio_atom.id, nil, "my")

    expect(no_audio_atom.reload.metadata["diarization_queued"]).to be(false)
  end

  it "auto-identifies solo owner voice and enrolls owner voice_sample when recording solo" do
    user.update!(name: "Harris Owner", voice_sample: nil)
    atom = user.atoms.create!(
      title: "Solo Voice Note",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      recording_status: AtomConstants::RecordingStatus::COMPLETED
    )
    asset = atom.assets.create!(
      name: "solo.wav",
      title: "Solo Audio",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "recordings/solo.wav",
      url: "https://storage.example.com/solo.wav"
    )

    job = described_class.new
    allow(job).to receive(:download).with(asset.url).and_return("RIFFDATA".b)
    allow(SpeechService::Diarizer).to receive(:diarize_full_audio).and_return(
      [ { speaker: "Blazing Fox", text: "Notes to myself.", start_s: 0.0, end_s: 3.0 } ]
    )
    allow(SpeechService::VoiceSampleService).to receive(:extract_from_audio_bytes)
      .and_return("bXAzX3NhbXBsZQ==")
    allow(SocketService::Client).to receive(:broadcast)

    job.perform(atom.id)

    expect(atom.reload.transcript_segments.first["speaker"]).to eq("Harris Owner")
    expect(user.reload.voice_sample).to eq("bXAzX3NhbXBsZQ==")
  end
end
