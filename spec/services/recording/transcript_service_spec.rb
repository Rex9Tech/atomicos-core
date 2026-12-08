# frozen_string_literal: true

require "rails_helper"

RSpec.describe Recording::TranscriptService do
  let(:user) { create(:user) }
  let(:recording) { user.recordings.create!(title: "Product Sync", status: RecordingConstants::Status::RECORDING) }

  describe ".append!" do
    it "always returns an ordered array even for a single short slice and updates idempotently" do
      created = described_class.append!(
        recording: recording,
        sequence_index: 0,
        segments: [ { speaker: "Speaker 1", text: "Hello team", start: 0.5, end: 2.0 } ],
        started_at_secs: 0.5,
        ended_at_secs: 2.0
      )

      expect(created).to be_an(Array)
      expect(created.size).to eq(1)
      expect(created.first).to be_a(Recording::Transcript)
      expect(created.first.sequence_index).to eq(0)
      expect(created.first.text).to eq("Hello team")

      updated = described_class.append!(
        recording: recording,
        sequence_index: 0,
        segments: [ { speaker: "Speaker 1", text: "Hello everyone", start: 0.5, end: 2.5 } ],
        started_at_secs: 0.5,
        ended_at_secs: 2.5
      )

      expect(updated.size).to eq(1)
      expect(updated.first.id).to eq(created.first.id)
      expect(recording.transcripts.count).to eq(1)
      expect(described_class.full_text_for(recording)).to eq("Hello everyone")
    end

    it "splits oversized batches into consecutive sequence_index rows using configurable limits" do
      allow(SettingService).to receive(:get).and_call_original
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_MEETING_TRANSCRIPT_MAX_SEGMENTS).and_return(2)
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_MEETING_TRANSCRIPT_MAX_CHARS).and_return(150)

      segments = 5.times.map do |index|
        { speaker: "Speaker #{(index % 2) + 1}", text: "Turn #{index + 1} content", start: index * 2.0, end: (index + 1) * 2.0 }
      end

      rows = described_class.append!(recording: recording, sequence_index: 0, segments: segments)

      expect(rows.map(&:sequence_index)).to eq([ 0, 1, 2 ])
      expect(described_class.all_segments_for(recording).size).to eq(5)
      expect(described_class.full_text_for(recording)).to include("Turn 1 content", "Turn 5 content")
    end
  end

  describe ".store_full!" do
    it "stores plain text across consecutive Recording::Transcript rows and attaches to Atom" do
      allow(SettingService).to receive(:get).and_call_original
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_MEETING_TRANSCRIPT_MAX_CHARS).and_return(120)
      atom = user.atoms.create!(
        title: recording.title,
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::PROCESSING
      )

      long_text = Array.new(6) { |idx| "Section #{idx + 1}: important project milestones discussed in detail." }.join("\n\n")
      rows = described_class.store_full!(recording: recording, atom: atom, text: long_text)

      expect(rows.size).to be >= 2
      expect(rows.all? { |row| row.atom_id == atom.id }).to be(true)
      expect(described_class.full_text_for(atom)).to include("Section 1:", "Section 6:")
    end
  end
end
