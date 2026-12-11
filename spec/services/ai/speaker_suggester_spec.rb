# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::SpeakerSuggester do
  let(:user) { create(:user, credits: 25.0) }
  let(:atom) do
    user.atoms.create!(
      title: "Product Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      transcript_segments: [
        { "speaker" => "Speaker 1", "text" => "Hi everyone, this is Thura from engineering." },
        { "speaker" => "Speaker 2", "text" => "Hey Thura, Su Myat here covering design." }
      ]
    )
  end

  it "returns [] when atom is nil, transcript is blank, or credits are insufficient" do
    expect(described_class.suggest_for(nil)).to eq([])

    empty_atom = user.atoms.create!(title: "Empty", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED)
    expect(described_class.suggest_for(empty_atom)).to eq([])

    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)
    expect(described_class.suggest_for(atom)).to eq([])
  end

  it "returns cached suggested_speakers unless refresh: true" do
    atom.metadata.suggested_speakers = %w[Thura Su\ Myat]
    atom.update!(metadata: atom.metadata)

    allow(Ai::RunService).to receive(:execute_prompt)
    expect(described_class.suggest_for(atom)).to eq(%w[Thura Su\ Myat])
    expect(Ai::RunService).not_to have_received(:execute_prompt)
  end

  it "calls Ai::RunService, parses TOON, filters generic/duplicate labels, caps at MAX_SUGGESTIONS, and persists" do
    toon = <<~TOON
      ```toon
      suggestions[7]: Thura,Speaker 1,thura,Su Myat (Design),A,Ko Min,Lead Host
      ```
    TOON
    allow(Ai::RunService).to receive(:execute_prompt).and_return(
      AiConstants::ResponseKeys::CHOICES => [
        { AiConstants::ResponseKeys::MESSAGE => { AiConstants::ResponseKeys::CONTENT => toon } }
      ]
    )

    result = described_class.suggest_for(atom, refresh: true)

    expect(result).to eq([ "Thura", "Su Myat (Design)", "Ko Min", "Lead Host" ])
    expect(atom.reload.metadata.suggested_speakers).to eq([ "Thura", "Su Myat (Design)", "Ko Min", "Lead Host" ])
  end

  it "returns [] when AI provider returns an error" do
    allow(Ai::RunService).to receive(:execute_prompt).and_return(error: "rate limited")

    expect(described_class.suggest_for(atom, refresh: true)).to eq([])
  end

  it "prepends verified calendar participants ahead of transcript suggestions" do
    Contacts::SyncService.attach_to_atom!(
      atom: atom,
      contacts: [ { email: "guts@example.com", name: "Guts", rsvp_status: "accepted" } ]
    )
    toon = <<~TOON
      ```toon
      suggestions[2]: Thura,Su Myat
      ```
    TOON
    allow(Ai::RunService).to receive(:execute_prompt).and_return(
      AiConstants::ResponseKeys::CHOICES => [
        { AiConstants::ResponseKeys::MESSAGE => { AiConstants::ResponseKeys::CONTENT => toon } }
      ]
    )

    result = described_class.suggest_for(atom, refresh: true)

    expect(result).to eq([ "Guts", "Thura", "Su Myat" ])
  end
end
