# frozen_string_literal: true

require "rails_helper"

RSpec.describe "StorageService providers and client" do
  describe StorageService::Client do
    it "raises Error when STORAGE_PROVIDER is unknown" do
      described_class.instance_variable_set(:@provider, nil)
      stub_const("AppConfig::STORAGE_PROVIDER", "unknown_backend")

      expect { described_class.url("file.png") }.to raise_error(StorageService::Error, /Unknown storage provider/)
    ensure
      described_class.instance_variable_set(:@provider, nil)
    end
  end

  describe StorageService::Local do
    it "supports upload, exists?, url, copy, move, list, download, and delete on local disk" do
      Dir.mktmpdir("atomicos_local_storage") do |dir|
        stub_const("AppConfig::LOCAL_STORAGE_PATH", dir)
        local = described_class.new
        src = Tempfile.new([ "hello", ".txt" ])
        src.write("local storage payload")
        src.flush

        uploaded = local.upload(src.path, storage_key: "docs/hello.txt")
        expect(uploaded[:storage_key]).to eq("docs/hello.txt")
        expect(uploaded[:url]).to eq("/storage/docs/hello.txt")
        expect(local.exists?("docs/hello.txt")).to be(true)

        copied = local.copy("docs/hello.txt", "docs/hello_copy.txt")
        expect(local.exists?(copied[:storage_key])).to be(true)

        moved = local.move("docs/hello_copy.txt", "docs/hello_moved.txt")
        expect(local.exists?(moved[:storage_key])).to be(true)
        expect(local.exists?("docs/hello_copy.txt")).to be(false)

        dest = File.join(dir, "dl_#{SecureRandom.hex(4)}.txt")
        local.download("docs/hello.txt", dest)
        expect(File.read(dest)).to eq("local storage payload")

        expect(local.list("docs/*").map { |i| i[:storage_key] }).to include("docs/hello.txt")
        expect(local.delete("docs/hello.txt")).to be(true)
        expect(local.exists?("docs/hello.txt")).to be(false)
      ensure
        src&.close!
      end
    end
  end

  describe StorageService::Cloudinary do
    subject(:adapter) do
      stub_const("AppConfig::CLOUDINARY_CLOUD_NAME", "demo")
      stub_const("AppConfig::CLOUDINARY_API_KEY", "key")
      stub_const("AppConfig::CLOUDINARY_API_SECRET", "secret")
      described_class.new
    end

    it "delegates upload, delete, and url to Cloudinary SDK and wraps errors" do
      allow(::Cloudinary::Uploader).to receive(:upload).and_return(
        "public_id" => "avatars/pic",
        "secure_url" => "https://res.cloudinary.com/demo/image/upload/avatars/pic.png",
        "bytes" => 256,
        "format" => "png",
        "resource_type" => "image"
      )
      uploaded = adapter.upload("/tmp/pic.png", storage_key: "avatars/pic", resource_type: "image")
      expect(uploaded[:storage_key]).to eq("avatars/pic")

      allow(::Cloudinary::Uploader).to receive(:destroy).and_return("result" => "ok")
      expect(adapter.delete("avatars/pic", resource_type: "image")).to be(true)

      allow(::Cloudinary::Utils).to receive(:cloudinary_url).and_return("https://res.cloudinary.com/demo/avatars/pic")
      expect(adapter.url("avatars/pic")).to include("res.cloudinary.com")

      allow(::Cloudinary::Uploader).to receive(:destroy).and_return("result" => "denied", "error" => { "message" => "Denied" })
      expect { adapter.delete("avatars/pic") }.to raise_error(StorageService::DeleteError, "Denied")
    end
  end
end
