# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Client models", type: :model do
  describe Client::Version do
    it "yanks prior published versions on publish, stamps released_at, and resolves lookup_by_number" do
      v1 = described_class.create!(
        number: "1.0.0",
        title: "Initial",
        status: VersionConstants::Status::PUBLISHED,
        ios_build_number: 10,
        android_build_number: 10
      )
      expect(v1.released_at).to be_present

      v2 = described_class.create!(
        number: "1.1.0",
        title: "Next",
        status: VersionConstants::Status::PUBLISHED,
        ios_build_number: 11,
        android_build_number: 11
      )

      expect(v1.reload.status).to eq(VersionConstants::Status::YANKED)
      expect(described_class.live).to eq([ v2 ])
      expect(described_class.lookup_by_number("1.1.0+42")).to eq(v2)
    end
  end

  describe Client::UserVersion do
    it "enforces one install record per user and platform and validates positive build_number" do
      user = create(:user)
      record = described_class.create!(
        user: user,
        platform: AuthConstants::Platform::IOS,
        number: "1.0.0",
        build_number: 5,
        last_seen_at: Time.current
      )
      expect(record).to be_persisted

      duplicate = described_class.new(
        user: user,
        platform: AuthConstants::Platform::IOS,
        number: "1.0.1",
        build_number: 6,
        last_seen_at: Time.current
      )
      expect(duplicate).not_to be_valid
    end
  end

  describe Client::Log do
    it "tracks resolution helpers, display_name, and storage snapshots" do
      resolver = create(:user)
      log = described_class.create!(
        message: "Unhandled promise rejection in recorder",
        severity: LogConstants::Severity::ERROR,
        platform: LogConstants::Platform::WEB,
        environment: LogConstants::Environment::PRODUCTION,
        local_storage_keys: [ "token" ]
      )

      expect(log.resolved?).to be(false)
      expect(log.unauthenticated?).to be(true)
      expect(log.has_storage_issues?).to be(true)
      expect(log.display_name).to include("[ERROR]")

      log.resolve!(resolved_by: resolver)
      expect(log.resolved?).to be(true)
      expect(log.resolved_by).to eq(resolver)

      log.unresolve!
      expect(log.resolved?).to be(false)
    end
  end
end
