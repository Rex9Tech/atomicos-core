# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::RunService do
  let(:user) { create(:user) }
  let!(:profile) { Ai::ProfileService.resolve!(AiConstants::ProfileKey::CHAT) }

  describe ".execute_chat" do
    it "records an Ai::Run and updates telemetry on completion" do
      fake_response = {
        "id" => "run-123",
        "choices" => [ { "message" => { "content" => "Hello from AI!" } } ],
        "usage" => { "prompt_tokens" => 15, "completion_tokens" => 8, "total_tokens" => 23 }
      }
      allow(Ai::Providers::Client).to receive(:chat).and_return(fake_response)

      result = described_class.execute_chat(
        user: user,
        feature: AiConstants::RunFeature::CHAT,
        profile_key: profile.key,
        messages: [ { role: "user", content: "Hi" } ]
      )

      expect(result).to eq(fake_response)

      run = Ai::Run.last
      expect(run.user).to eq(user)
      expect(run.profile).to eq(profile)
      expect(run.status).to eq(AiConstants::RunStatus::COMPLETED)
      expect(run.output_chars).to eq("Hello from AI!".length)
      expect(run.prompt_tokens).to eq(15)
      expect(run.completion_tokens).to eq(8)
      expect(run.total_tokens).to eq(23)
      expect(run.latency_ms).to be >= 0
    end

    it "records failure telemetry when LLM returns error" do
      allow(Ai::Providers::Client).to receive(:chat).and_return({
        error: "AI service is temporarily unavailable",
        http_status: 429,
        raw_error: "API rate limit exceeded",
        deprecated_model: false
      })

      described_class.execute_chat(
        user: user,
        feature: AiConstants::RunFeature::CHAT,
        profile_key: profile.key,
        messages: [ { role: "user", content: "Hi" } ]
      )

      run = Ai::Run.last
      expect(run.status).to eq(AiConstants::RunStatus::FAILED)
      expect(run.error).to eq("AI service is temporarily unavailable")
      expect(run.metadata.http_status).to eq(429)
      expect(run.metadata.provider_error).to eq("API rate limit exceeded")
    end

    it "auto-migrates deprecated model to an adjacent affordable model and retries transparently" do
      profile.update!(provider: "gemini", model: "gemini-3.5-flash-lite")
      super_admin = create(:user)
      role = Iam::Role.find_or_create_by!(name: IamConstants::Role::SUPER_ADMIN) { |r| r.description = "Full access" }
      Iam::UserRole.find_or_create_by!(user: super_admin, role: role)
      allow(NotificationService::Center).to receive(:ai_model_deprecated)

      call_models = []
      allow(Ai::Providers::Client).to receive(:chat) do |kwargs|
        call_models << kwargs[:model]
        if kwargs[:model] == "gemini-3.5-flash-lite"
          {
            error: "AI service is temporarily unavailable",
            http_status: 404,
            raw_error: "models/gemini-3.5-flash-lite is not found for API version v1beta",
            deprecated_model: true
          }
        else
          {
            "choices" => [ { "message" => { "content" => "Recovered transparently!" } } ],
            "usage" => { "prompt_tokens" => 12, "completion_tokens" => 6, "total_tokens" => 18 }
          }
        end
      end

      result = described_class.execute_chat(
        user: user,
        feature: AiConstants::RunFeature::CHAT,
        profile_key: profile.key,
        messages: [ { role: "user", content: "Hi" } ]
      )

      expect(result[:error]).to be_nil
      expect(result.dig("choices", 0, "message", "content")).to eq("Recovered transparently!")
      expect(call_models).to eq([ "gemini-3.5-flash-lite", "gemini-3.6-flash" ])
      expect(profile.reload.model).to eq("gemini-3.6-flash")
      expect(Ai::Run.last.status).to eq(AiConstants::RunStatus::COMPLETED)
      expect(Ai::Run.last.model).to eq("gemini-3.6-flash")
      expect(NotificationService::Center).to have_received(:ai_model_deprecated).once
    end
  end

  describe ".execute_summarize" do
    let!(:summarize_profile) { Ai::ProfileService.resolve!(AiConstants::ProfileKey::SUMMARIZE) }

    it "runs map-reduce summarization for long transcripts without truncation and uses device locale" do
      allow(SettingService).to receive(:get).and_call_original
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_SUMMARY_CHUNK_MAX_CHARS).and_return(1_000)
      long_transcript = Array.new(3) { |i| "Section #{i} discussion: #{'detail ' * 100}." }.join("\n\n")
      captured_prompts = []

      allow(Ai::Providers::Client).to receive(:chat) do |kwargs|
        captured_prompts << kwargs[:messages].first[:content]
        {
          "choices" => [ { "message" => { "content" => "Chunk or final summary" } } ],
          "usage" => { "prompt_tokens" => 50, "completion_tokens" => 20, "total_tokens" => 70 }
        }
      end

      result = described_class.execute_summarize(
        user: user,
        text: long_transcript,
        profile_key: summarize_profile.key,
        locale: "my-MM",
        metadata: { flow: "recording_finish" }
      )

      expect(result[:error]).to be_nil
      expect(captured_prompts.size).to be >= 3
      expect(captured_prompts.first).to include("Burmese (Myanmar language)")
      expect(captured_prompts.last).to include("Burmese (Myanmar language)")
      expect(Ai::Run.where(feature: AiConstants::RunFeature::SUMMARIZE).count).to eq(captured_prompts.size)
    end
  end

  describe ".list" do
    it "filters runs by feature, status, and user" do
      run1 = create(:ai_run, user: user, feature: AiConstants::RunFeature::CHAT, status: AiConstants::RunStatus::COMPLETED)
      run2 = create(:ai_run, user: user, feature: AiConstants::RunFeature::SUMMARIZE, status: AiConstants::RunStatus::FAILED)

      expect(described_class.list(feature: AiConstants::RunFeature::CHAT)).to include(run1)
      expect(described_class.list(feature: AiConstants::RunFeature::CHAT)).not_to include(run2)
      expect(described_class.list(status: AiConstants::RunStatus::FAILED)).to include(run2)
    end
  end

  describe ".start_transcribe / .finish_transcribe" do
    it "records a profile-less transcribe run and prices it by audio duration" do
      stub_const("AppConfig::GEMINI_LIVE_AUDIO_USD_PER_MINUTE", 0.0015)

      run = described_class.start_transcribe(
        user: user,
        provider: AiConstants::Provider::GEMINI,
        model: AppConfig::GEMINI_LIVE_MODEL,
        metadata: { "endpoint" => "speech_live", "language" => "my-MM" }
      )

      expect(run.feature).to eq(AiConstants::RunFeature::TRANSCRIBE)
      expect(run.profile).to be_nil
      expect(run.status).to eq(AiConstants::RunStatus::PROCESSING)

      described_class.finish_transcribe(run, audio_seconds: 90.0, transcript_chars: 120, latency_ms: 95_000)

      run.reload
      expect(run.status).to eq(AiConstants::RunStatus::COMPLETED)
      expect(run.output_chars).to eq(120)
      expect(run.latency_ms).to eq(95_000)
      expect(run.metadata.audio_seconds).to eq(90.0)
      expect(run.cost).to be_within(0.000001).of(0.00225)
    end

    it "leaves cost at 0.0 for non-Gemini live providers (no rate configured)" do
      run = described_class.start_transcribe(user: user, provider: AiConstants::Provider::AZURE, model: "azure-speech")

      described_class.finish_transcribe(run, audio_seconds: 60.0)

      run.reload
      expect(run.status).to eq(AiConstants::RunStatus::COMPLETED)
      expect(run.cost.to_f).to eq(0.0)
    end

    it "records errors onto the run" do
      run = described_class.start_transcribe(user: user, provider: AiConstants::Provider::GEMINI, model: AppConfig::GEMINI_LIVE_MODEL)

      described_class.finish_transcribe(run, audio_seconds: 12.5, error: "provider exploded")

      run.reload
      expect(run.status).to eq(AiConstants::RunStatus::FAILED)
      expect(run.error).to eq("provider exploded")
    end
  end

  describe ".execute_summarize resumable map-reduce" do
    it "resumes from cached chunk summaries after a mid-run failure and clears cache upon completion" do
      create(:ai_profile, key: AiConstants::ProfileKey::SUMMARIZE, name: "Summarize", model: "gemini-3.5-flash-lite", provider: AiConstants::Provider::GEMINI)
      allow(SettingService).to receive(:get).and_call_original
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_SUMMARY_CHUNK_MAX_CHARS).and_return(1000)

      atom = user.atoms.create!(
        title: "Long Recording",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::PROCESSING
      )
      long_text = ("Section alpha discussion point. " * 40) + "\n\n" + ("Section beta decision point. " * 40)

      call_count = 0
      allow(Ai::Providers::Client).to receive(:chat) do
        call_count += 1
        if call_count == 1
          {
            AiConstants::ResponseKeys::CHOICES => [
              { AiConstants::ResponseKeys::MESSAGE => { AiConstants::ResponseKeys::CONTENT => "Part 1 summary" } }
            ],
            AiConstants::UsageKeys::USAGE => { AiConstants::UsageKeys::TOTAL_TOKENS => 10 }
          }
        elsif call_count == 2
          { error: "Temporary 503" }
        else
          {
            AiConstants::ResponseKeys::CHOICES => [
              { AiConstants::ResponseKeys::MESSAGE => { AiConstants::ResponseKeys::CONTENT => "Completed synthesis" } }
            ],
            AiConstants::UsageKeys::USAGE => { AiConstants::UsageKeys::TOTAL_TOKENS => 15 }
          }
        end
      end

      first_attempt = described_class.execute_summarize(user: user, text: long_text, atom: atom)
      expect(first_attempt[:error]).to eq("Temporary 503")
      atom.reload
      expect(atom.metadata.summary_chunks&.dig("parts")).to eq("0" => "Part 1 summary")

      # Retry should skip chunk 0 and only invoke chat for remaining chunk(s) + final synthesis
      second_attempt = described_class.execute_summarize(user: user, text: long_text, atom: atom)
      expect(second_attempt[:error]).to be_nil
      expect(Ai::Providers::Client.text_from(second_attempt)).to eq("Completed synthesis")
      expect(atom.reload.metadata.summary_chunks).to be_nil
    end
  end
end
