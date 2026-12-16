# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::AssembleRecordingSegmentsJob do
  let(:user) { create(:user) }
  let(:atom) do
    user.atoms.create!(
      title: "Team Meeting",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      transcript_segments: [ { "speaker" => "Speaker 1", "text" => "Hello team" } ]
    )
  end

  it "re-attaches a single segment directly to the atom and queues diarization" do
    recording = Recording.create!(user: user, atom: atom, title: "Solo Session", status: RecordingConstants::Status::COMPLETED, duration_secs: 280)
    seg_asset = create(
      :asset,
      creator: user,
      assetable: recording,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "user/#{user.id}/seg_0.m4a",
      url: "https://storage.example.com/seg_0.m4a",
      name: "seg_0.m4a",
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "m4a",
      source: AssetConstants::AssetSource::UPLOAD
    )
    recording.metadata.audio_segments = [
      { "sequence_index" => 0, "asset_id" => seg_asset.id, "duration_secs" => 280 }
    ]
    recording.save!

    expect do
      described_class.perform_now(recording.id, "en")
    end.to have_enqueued_job(Atoms::DiarizeTranscriptJob).with(atom.id, "en")

    expect(seg_asset.reload.assetable).to eq(atom)
    expect(recording.reload.metadata.segments_finalized).to be(true)
  end

  it "concatenates multiple segments via ffmpeg copy or AAC fallback, attaches merged asset, and cleans up segment assets" do
    recording = Recording.create!(user: user, atom: atom, title: "Long Sync", status: RecordingConstants::Status::COMPLETED, duration_secs: 610)
    seg0 = create(
      :asset,
      creator: user,
      assetable: recording,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "user/#{user.id}/seg_0.m4a",
      url: "https://storage.example.com/seg_0.m4a",
      name: "seg_0.m4a",
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "m4a",
      source: AssetConstants::AssetSource::UPLOAD
    )
    seg1 = create(
      :asset,
      creator: user,
      assetable: recording,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "user/#{user.id}/seg_1.m4a",
      url: "https://storage.example.com/seg_1.m4a",
      name: "seg_1.m4a",
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "m4a",
      source: AssetConstants::AssetSource::UPLOAD
    )
    recording.metadata.audio_segments = [
      { "sequence_index" => 0, "asset_id" => seg0.id, "duration_secs" => 300 },
      { "sequence_index" => 1, "asset_id" => seg1.id, "duration_secs" => 310 }
    ]
    recording.save!

    allow(StorageService::Client).to receive(:download) do |_key, dest|
      File.binwrite(dest, "fake-audio-bytes")
      dest
    end

    copy_calls = 0
    aac_calls = 0
    allow(Open3).to receive(:capture3) do |*cmd|
      out_path = cmd.last
      if cmd.include?("-c") && cmd.include?("copy")
        copy_calls += 1
        [ "", "codec mismatch", instance_double(Process::Status, success?: false) ]
      else
        aac_calls += 1
        File.binwrite(out_path, "merged-aac-payload")
        [ "", "", instance_double(Process::Status, success?: true) ]
      end
    end

    allow(StorageService::Client).to receive(:upload).and_return(
      storage_key: "user/#{user.id}/general_recording_merged.m4a",
      url: "https://storage.example.com/merged.m4a",
      bytes: 18,
      format: "m4a"
    )
    allow(StorageService::Client).to receive(:delete).and_return(true)

    expect do
      described_class.perform_now(recording.id, "my")
    end.to have_enqueued_job(Atoms::DiarizeTranscriptJob).with(atom.id, "my")

    expect(copy_calls).to eq(1)
    expect(aac_calls).to eq(1)
    expect(recording.reload.metadata.segments_finalized).to be(true)
    expect(Asset.find_by(id: seg0.id)).to be_nil
    expect(Asset.find_by(id: seg1.id)).to be_nil

    merged = atom.assets.reload.first
    expect(merged).to be_present
    expect(merged.extension).to eq("m4a")
    expect(merged.duration_secs).to eq(610)

    # Second run is a complete no-op (idempotency guard).
    expect do
      described_class.perform_now(recording.id, "my")
    end.not_to have_enqueued_job(Atoms::DiarizeTranscriptJob)
  end

  it "queues full server STT for caption-off segmented recordings when credits suffice" do
    caption_off_atom = user.atoms.create!(
      title: "Silent Session",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING
    )
    recording = Recording.create!(user: user, atom: caption_off_atom, title: "Silent Session", status: RecordingConstants::Status::COMPLETED, duration_secs: 180)
    seg_asset = create(
      :asset,
      creator: user,
      assetable: recording,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "user/#{user.id}/seg_silent.m4a",
      url: "https://storage.example.com/seg_silent.m4a",
      name: "seg_silent.m4a",
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "m4a",
      source: AssetConstants::AssetSource::UPLOAD
    )
    recording.metadata.audio_segments = [
      { "sequence_index" => 0, "asset_id" => seg_asset.id, "duration_secs" => 180 }
    ]
    recording.save!

    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(true)

    expect do
      described_class.perform_now(recording.id, "en")
    end.to have_enqueued_job(Atoms::ProcessAssetContentJob).with(caption_off_atom.id, "en")

    expect(caption_off_atom.reload.metadata.server_stt_queued).to be(true)
  end

  it "marks caption-off atom failed when user lacks credits for server STT" do
    caption_off_atom = user.atoms.create!(
      title: "No Credit Session",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING
    )
    recording = Recording.create!(user: user, atom: caption_off_atom, title: "No Credit Session", status: RecordingConstants::Status::COMPLETED, duration_secs: 90)
    seg_asset = create(
      :asset,
      creator: user,
      assetable: recording,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "user/#{user.id}/seg_nocred.m4a",
      url: "https://storage.example.com/seg_nocred.m4a",
      name: "seg_nocred.m4a",
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "m4a",
      source: AssetConstants::AssetSource::UPLOAD
    )
    recording.metadata.audio_segments = [
      { "sequence_index" => 0, "asset_id" => seg_asset.id, "duration_secs" => 90 }
    ]
    recording.save!

    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)
    allow(Atoms::ProcessAssetContentJob).to receive(:notify_insufficient_credits)

    expect do
      described_class.perform_now(recording.id, "en")
    end.not_to have_enqueued_job(Atoms::ProcessAssetContentJob)

    caption_off_atom.reload
    expect(caption_off_atom.status).to eq(AtomConstants::Status::FAILED)
    expect(caption_off_atom.metadata.failure_reason).to eq(AtomConstants::FailureReason::INSUFFICIENT_CREDITS)
    expect(Atoms::ProcessAssetContentJob).to have_received(:notify_insufficient_credits).with(caption_off_atom)
  end
end
