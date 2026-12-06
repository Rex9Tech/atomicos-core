# frozen_string_literal: true

require "rails_helper"

RSpec.describe Recording, type: :model do
  let(:user) { create(:user) }

  it "validates title presence and status inclusion" do
    recording = user.recordings.create!(
      title: "Board Sync",
      status: RecordingConstants::Status::RECORDING
    )

    expect(recording).to be_valid
    expect(user.recordings.new(title: "Invalid", status: "bogus")).not_to be_valid
  end
end
