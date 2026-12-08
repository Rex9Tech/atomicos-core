# frozen_string_literal: true

require "rails_helper"

RSpec.describe Client::VersionService do
  describe ".check" do
    let!(:live_version) do
      Client::Version.create!(
        number: "2.0.0",
        title: "Major Release",
        status: VersionConstants::Status::PUBLISHED,
        is_force_update: true,
        ios_build_number: 200,
        android_build_number: 250
      )
    end

    before do
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::STORE_IOS_URL).and_return("https://apps.apple.com/app/id1")
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::STORE_ANDROID_URL).and_return("https://play.google.com/store/apps/details?id=1")
    end

    it "requires force update when client semver is behind live force-update release" do
      result = described_class.check(version: "1.9.0", platform: AuthConstants::Platform::IOS)

      expect(result.latest).to eq(live_version)
      expect(result.update_required).to be(true)
      expect(result.must_update).to be(true)
      expect(result.skip_premium).to be(false)
      expect(result.store_url).to eq("https://apps.apple.com/app/id1")
    end

    it "detects lower build numbers on identical semver and parses embedded +build suffix" do
      result = described_class.check(version: "2.0.0+200", platform: AuthConstants::Platform::ANDROID)

      expect(result.update_required).to be(true)
      expect(result.must_update).to be(true)
      expect(result.store_url).to eq("https://play.google.com/store/apps/details?id=1")
    end

    it "flags skip_premium when client build/version exceeds live published release" do
      ahead_semver = described_class.check(version: "2.1.0", platform: AuthConstants::Platform::IOS)
      expect(ahead_semver.skip_premium).to be(true)
      expect(ahead_semver.update_required).to be(false)

      ahead_build = described_class.check(version: "2.0.0", platform: AuthConstants::Platform::IOS, build_number: 205)
      expect(ahead_build.skip_premium).to be(true)
    end
  end
end
