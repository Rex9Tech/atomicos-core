# frozen_string_literal: true

require "rails_helper"

RSpec.describe Client::UserVersionService do
  let(:user) { create(:user) }

  it "upserts install version per (user, platform), validates build number, and links Client::Version" do
    release = Client::Version.create!(
      number: "1.5.0",
      title: "v1.5",
      status: VersionConstants::Status::PUBLISHED,
      ios_build_number: 15
    )

    first = described_class.create(user: user, platform: AuthConstants::Platform::IOS, number: "1.5.0", build_number: "15")
    expect(first.version).to eq(release)
    expect(first.build_number).to eq(15)

    second = described_class.create(user: user, platform: AuthConstants::Platform::IOS, number: "1.5.0", build_number: "-3")
    expect(second.id).to eq(first.id)
    expect(second.build_number).to be_nil
  end
end
