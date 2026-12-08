# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::Run, type: :model do
  let(:user) { create(:user) }
  let(:profile) { create(:ai_profile) }

  it "requires profile for LLM features but permits nil profile for live transcription" do
    llm_run = described_class.new(
      user: user,
      profile: nil,
      feature: AiConstants::RunFeature::CHAT,
      provider: AiConstants::Provider::DEEPSEEK,
      model: "deepseek-chat",
      status: AiConstants::RunStatus::COMPLETED
    )
    expect(llm_run).not_to be_valid

    llm_run.profile = profile
    expect(llm_run).to be_valid

    speech_run = described_class.new(
      user: user,
      profile: nil,
      feature: AiConstants::RunFeature::TRANSCRIBE,
      provider: AiConstants::Provider::GEMINI,
      model: "gemini-2.5-flash",
      status: AiConstants::RunStatus::PROCESSING
    )
    expect(speech_run).to be_valid
  end
end
