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
    allow(job).to receive(:download_to_file) do |_asset, path|
      File.binwrite(path, "RIFFDATA")
      true
    end
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      {
        segments: [
          { speaker: "Rex", text: "Hello", start_s: 0.0, end_s: 1.0 },
          { speaker: "Burning Tiger", text: "Hi Rex", start_s: 1.1, end_s: 2.0 }
        ],
        model: "gemini-3.8-flash",
        usage: { "promptTokenCount" => 1000, "candidatesTokenCount" => 100, "totalTokenCount" => 1100 },
        audio_seconds: 2.0
      }
    )
    allow(SocketService::Client).to receive(:broadcast)

    job.perform(atom.id)

    atom.reload
    expect(atom.metadata["diarized"]).to be(true)
    expect(atom.participants_count).to eq(2)
    expect(atom.transcript_segments.map { |s| s["speaker"] }).to eq([ "Rex", "Burning Tiger" ])
    diarize_run = Ai::Run.find_by(feature: AiConstants::RunFeature::DIARIZE)
    expect(diarize_run).to be_present
    expect(diarize_run.model).to eq("gemini-3.8-flash")
    expect(diarize_run.prompt_tokens).to eq(1000)
    expect(diarize_run.completion_tokens).to eq(100)
    expect(diarize_run.cost.to_f).to be > 0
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
    allow(job).to receive(:download_to_file) do |_asset, path|
      File.binwrite(path, "RIFFDATA")
      true
    end
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      { segments: [ { speaker: "Rex", text: "Ship tomorrow", start_s: 0.0, end_s: 1.5 } ], model: "gemini-3.8-flash", usage: nil, audio_seconds: 1.5 }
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
    allow(job).to receive(:download_to_file) do |_asset, path|
      File.binwrite(path, "RIFFDATA")
      true
    end
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      { segments: [ { speaker: "Blazing Fox", text: "Notes to myself.", start_s: 0.0, end_s: 3.0 } ], model: "gemini-3.8-flash", usage: nil, audio_seconds: 3.0 }
    )
    allow(SpeechService::VoiceSampleService).to receive(:extract_from_audio_file)
      .and_return("bXAzX3NhbXBsZQ==")
    allow(SocketService::Client).to receive(:broadcast)

    job.perform(atom.id)

    expect(atom.reload.transcript_segments.first["speaker"]).to eq("Harris Owner")
    expect(user.reload.voice_sample).to eq("bXAzX3NhbXBsZQ==")
  end

  it "preloads a linked AtomicOS user's voice_sample as a diarization reference even when contact.voice_sample is blank" do
    registered = create(:user, email: "guts_voice@example.com", name: "Guts Official", confirmed_at: Time.current, voice_sample: "dXNlcl92b2ljZQ==")
    owner_contact = user.contacts.create!(
      linked_user: registered,
      email: "guts_voice@example.com",
      display_name: "Guts",
      voice_sample: nil
    )
    atom = user.atoms.create!(
      title: "Guts Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      recording_status: AtomConstants::RecordingStatus::COMPLETED
    )
    asset = atom.assets.create!(
      name: "guts.wav",
      title: "Guts Sync Audio",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "recordings/guts.wav",
      url: "https://storage.example.com/guts.wav"
    )

    job = described_class.new
    allow(job).to receive(:download_to_file) do |_asset, path|
      File.binwrite(path, "RIFFDATA")
      true
    end
    allow(SpeechService::VoiceSampleService).to receive(:decode_to_pcm)
      .with("dXNlcl92b2ljZQ==")
      .and_return("PCM_GUTS")

    captured_refs = nil
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file) do |args|
      captured_refs = args[:reference_samples]
      { segments: [ { speaker: "Guts Official", text: "Let's ship.", start_s: 0.0, end_s: 2.0 } ], model: "gemini-3.8-flash", usage: nil, audio_seconds: 2.0 }
    end
    allow(SocketService::Client).to receive(:broadcast)

    job.perform(atom.id)

    expect(captured_refs).to include({ label: "Guts Official", pcm: "PCM_GUTS" })
    expect(atom.atom_contacts.kept.find_by!(contact: owner_contact).speaker_label).to eq("Guts Official")
  end

  it "falls back to full audio transcription when diarization covers less than 35% of a long recording" do
    atom = user.atoms.create!(
      title: "Long Recording",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      duration_secs: 600,
      metadata: { "diarization_queued" => true }
    )
    atom.assets.create!(
      name: "long.wav",
      title: "Long Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "recordings/long.wav",
      url: "https://storage.example.com/long.wav"
    )

    job = described_class.new
    allow(job).to receive(:download_to_file) do |_asset, path|
      File.binwrite(path, "RIFFDATA")
      true
    end
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      { segments: [ { speaker: "Rex", text: "Intro only", start_s: 0.0, end_s: 15.0 } ], model: "gemini-3.8-flash", usage: nil, audio_seconds: 15.0 }
    )
    allow(SpeechService::Client).to receive(:speech_to_text_from_file).and_return(
      {
        text: "Complete full 10-minute meeting transcript recovered from audio.",
        model: "gemini-3.8-flash",
        duration_seconds: 600.0,
        usage: { "promptTokenCount" => 15_000, "candidatesTokenCount" => 1_800, "totalTokenCount" => 16_800 }
      }
    )

    expect do
      job.perform(atom.id, "en")
    end.to have_enqueued_job(Recordings::SummarizeAtomJob).with(atom.id, nil, "en")

    expect(atom.reload.transcript_segments.first["text"]).to eq("Complete full 10-minute meeting transcript recovered from audio.")
  end

  it "re-enqueues forced summarization when late audio arrives after a partial no-audio fallback summary" do
    atom = user.atoms.create!(
      title: "Late Audio Recovery",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      recording_status: AtomConstants::RecordingStatus::COMPLETED,
      summary_blocks: [ { "type" => "summary", "text" => "Partial opening summary." } ],
      metadata: { "diarization_queued" => true, "summarized_without_audio" => true }
    )
    atom.assets.create!(
      name: "late.m4a",
      title: "Voice Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "recordings/late.m4a",
      url: "https://storage.example.com/late.m4a"
    )

    job = described_class.new
    allow(job).to receive(:download_to_file) do |_asset, path|
      File.binwrite(path, "RIFFDATA")
      true
    end
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      { segments: [ { speaker: "Rex", text: "Full two-minute conversation recovered.", start_s: 0.0, end_s: 120.0 } ], model: "gemini-3.8-flash", usage: nil, audio_seconds: 120.0 }
    )

    expect do
      job.perform(atom.id, "en")
    end.to have_enqueued_job(Recordings::SummarizeAtomJob).with(atom.id, nil, "en", force: true)
  end
end
