# frozen_string_literal: true

require "rails_helper"

RSpec.describe Recording::Transcript, type: :model do
  let(:user) { create(:user) }
  let(:recording) { user.recordings.create!(title: "Sync Call", status: RecordingConstants::Status::RECORDING) }

  it "validates sequence_index, auto-syncs char_count, and orders slices ascending" do
    second = recording.transcripts.create!(sequence_index: 2, text: "Second chunk")
    first = recording.transcripts.create!(sequence_index: 0, text: "Hi")

    expect(first.char_count).to eq(2)
    expect(second.char_count).to eq(12)
    expect(recording.transcripts.ordered).to eq([ first, second ])

    duplicate = recording.transcripts.build(sequence_index: 0, text: "Dup")
    expect(duplicate).not_to be_valid

    first.discard!
    reused = recording.transcripts.build(sequence_index: 0, text: "Replacement")
    expect(reused).to be_valid
  end
end
