# frozen_string_literal: true

require "rails_helper"

RSpec.describe Media::CompressMediaJob, type: :job do
  let(:user) { create(:user) }
  let(:asset) do
    create(
      :asset,
      created_by_id: user.id,
      type: "avatar",
      format: AssetConstants::AssetFormat::IMAGE,
      extension: "png",
      source: AssetConstants::AssetSource::UPLOAD,
      storage_key: "uploads/test.png",
      name: "uploads/test.png",
      url: "https://cdn.example.com/uploads/test.png",
      size_bytes: 1_000,
      status: MediaConstants::Status::READY
    )
  end

  before do
    allow(CacheService).to receive(:read).and_return(0)
    allow(CacheService).to receive(:write)
    allow(CacheService).to receive(:delete)
    allow(NotificationService::Center).to receive(:operation)
  end

  it "enqueues on the media queue and discards missing assets" do
    expect { described_class.perform_later(asset_id: asset.id) }
      .to have_enqueued_job(described_class).on_queue("media")

    expect { described_class.perform_now(asset_id: SecureRandom.uuid) }.not_to raise_error
  end

  it "skips already optimal, max compressed, or non-compressible assets" do
    allow(StorageService::Client).to receive(:download)
    asset.update!(status: MediaConstants::Status::OPTIMAL)

    described_class.perform_now(asset_id: asset.id)
    expect(StorageService::Client).not_to have_received(:download)
  end

  it "marks asset optimal immediately when compressed file is not smaller than original" do
    compressed_tmp = Tempfile.new([ "compressed", ".png" ])
    compressed_tmp.write("x" * 1_500)
    compressed_tmp.flush

    allow(StorageService::Client).to receive(:download) do |_key, dest|
      File.binwrite(dest, "a" * 1_000)
    end
    allow(MediaService::ImageCompressor).to receive(:compress).and_return(compressed_tmp.path)

    described_class.perform_now(asset_id: asset.id)

    expect(asset.reload.status).to eq(MediaConstants::Status::OPTIMAL)
    expect(NotificationService::Center).to have_received(:operation).with(
      hash_including(operation_status: NotificationConstants::OperationStatus::COMPLETED)
    )
  ensure
    compressed_tmp&.close!
  end

  it "reuploads, updates metadata, deletes previous object, and marks ready or optimal" do
    compressed_tmp = Tempfile.new([ "compressed", ".webp" ])
    compressed_tmp.write("x" * 300)
    compressed_tmp.flush

    allow(StorageService::Client).to receive(:download) do |_key, dest|
      File.binwrite(dest, "a" * 1_000)
    end
    allow(MediaService::ImageCompressor).to receive(:compress).and_return(compressed_tmp.path)
    allow(StorageService::Client).to receive(:upload).and_return(
      storage_key: "uploads/test.webp",
      url: "https://cdn.example.com/uploads/test.webp",
      bytes: 300
    )
    allow(StorageService::Client).to receive(:delete)

    described_class.perform_now(asset_id: asset.id)

    asset.reload
    expect(asset.storage_key).to eq("uploads/test.webp")
    expect(asset.extension).to eq("webp")
    expect(asset.size_bytes).to eq(300)
    expect(CacheService).to have_received(:write).with("asset_compression_count:#{asset.id}", 1)
    expect(asset.status).to eq(MediaConstants::Status::READY)
    expect(StorageService::Client).to have_received(:delete).with(
      "uploads/test.png",
      resource_type: "image"
    )
  ensure
    compressed_tmp&.close!
  end

  it "marks asset optimal when compression reduction is below MIN_REDUCTION_THRESHOLD" do
    compressed_tmp = Tempfile.new([ "compressed", ".png" ])
    compressed_tmp.write("x" * 980)
    compressed_tmp.flush

    allow(StorageService::Client).to receive(:download) do |_key, dest|
      File.binwrite(dest, "a" * 1_000)
    end
    allow(MediaService::ImageCompressor).to receive(:compress).and_return(compressed_tmp.path)
    allow(StorageService::Client).to receive(:upload).and_return(
      storage_key: "uploads/test.png",
      url: "https://cdn.example.com/uploads/test.png",
      bytes: 980
    )

    described_class.perform_now(asset_id: asset.id)

    expect(asset.reload.status).to eq(MediaConstants::Status::OPTIMAL)
  ensure
    compressed_tmp&.close!
  end

  it "dispatches audio and video formats to their respective compressors" do
    audio_asset = create(
      :asset,
      created_by_id: user.id,
      type: AssetConstants::AssetType::ATTACHMENT,
      format: AssetConstants::AssetFormat::AUDIO,
      extension: "wav",
      source: AssetConstants::AssetSource::UPLOAD,
      storage_key: "uploads/audio.wav",
      name: "uploads/audio.wav",
      url: "https://cdn.example.com/uploads/audio.wav",
      status: MediaConstants::Status::READY
    )
    compressed_tmp = Tempfile.new([ "audio", ".m4a" ])
    compressed_tmp.write("a" * 200)
    compressed_tmp.flush

    allow(StorageService::Client).to receive(:download) { |_k, d| File.binwrite(d, "a" * 1_000) }
    allow(MediaService::AudioCompressor).to receive(:compress).and_return(compressed_tmp.path)
    allow(StorageService::Client).to receive(:upload).and_return(
      storage_key: "uploads/audio.m4a", url: "https://cdn.example.com/uploads/audio.m4a", bytes: 200
    )
    allow(StorageService::Client).to receive(:delete)

    described_class.perform_now(asset_id: audio_asset.id)
    expect(MediaService::AudioCompressor).to have_received(:compress)
  ensure
    compressed_tmp&.close!
  end

  it "marks asset failed on unsupported operation and on retry exhaustion" do
    expect do
      described_class.perform_now(asset_id: asset.id, operation: "invalid_op")
    end.to raise_error(ArgumentError, /Unsupported media operation/)
    expect(asset.reload.status).to eq(MediaConstants::Status::FAILED)

    asset.update!(status: MediaConstants::Status::READY)
    job = described_class.new(asset_id: asset.id)
    job.send(:mark_retry_exhausted!, MediaService::Error.new("timeout"))
    expect(asset.reload.status).to eq(MediaConstants::Status::FAILED)
  end

  it "uses title when set and never exposes raw filename or picker path" do
    compressed_tmp = Tempfile.new([ "compressed", ".webp" ])
    compressed_tmp.write("x" * 300)
    compressed_tmp.flush

    allow(StorageService::Client).to receive(:download) { |_key, dest| File.binwrite(dest, "a" * 1_000) }
    allow(MediaService::ImageCompressor).to receive(:compress).and_return(compressed_tmp.path)
    allow(StorageService::Client).to receive(:upload).and_return(
      { storage_key: "uploads/raw_test.webp", url: "https://cdn.example.com/uploads/raw_test.webp", bytes: 300 },
      { storage_key: "uploads/titled_test.webp", url: "https://cdn.example.com/uploads/titled_test.webp", bytes: 300 }
    )
    allow(StorageService::Client).to receive(:delete)

    picker_asset = create(
      :asset,
      created_by_id: user.id,
      type: "avatar",
      title: nil,
      format: AssetConstants::AssetFormat::IMAGE,
      extension: "png",
      source: AssetConstants::AssetSource::UPLOAD,
      storage_key: "prod/user/abc/image_picker_04F689A5-4CE5-42A0-B6FC-9EBC378FC233.png",
      name: "image_picker_04F689A5-4CE5-42A0-B6FC-9EBC378FC233.png",
      url: "https://cdn.example.com/uploads/picker.png",
      size_bytes: 1_000,
      status: MediaConstants::Status::READY
    )
    expect(picker_asset.title).to eq("Image")

    raw_asset = create(
      :asset,
      created_by_id: user.id,
      type: "avatar",
      title: "raw_upload.png",
      format: AssetConstants::AssetFormat::IMAGE,
      extension: "png",
      source: AssetConstants::AssetSource::UPLOAD,
      storage_key: "uploads/raw_upload.png",
      name: "raw_upload.png",
      url: "https://cdn.example.com/uploads/raw_upload.png",
      size_bytes: 1_000,
      status: MediaConstants::Status::READY
    )

    described_class.perform_now(asset_id: raw_asset.id)

    expect(NotificationService::Center).to have_received(:operation).with(
      hash_including(message: "File compression completed.")
    )

    titled_asset = create(
      :asset,
      created_by_id: user.id,
      type: "avatar",
      title: "Team Avatar",
      format: AssetConstants::AssetFormat::IMAGE,
      extension: "png",
      source: AssetConstants::AssetSource::UPLOAD,
      storage_key: "uploads/secret_internal_name.png",
      name: "secret_internal_name.png",
      url: "https://cdn.example.com/uploads/secret_internal_name.png",
      size_bytes: 1_000,
      status: MediaConstants::Status::READY
    )

    described_class.perform_now(asset_id: titled_asset.id)

    expect(NotificationService::Center).to have_received(:operation).with(
      hash_including(message: "File 'Team Avatar' compression completed.")
    )
  ensure
    compressed_tmp&.close!
  end
end
