require "rails_helper"
require "base64"

RSpec.describe SpeechLiveChannel, type: :channel do
  let(:user) { create(:user) }
  let(:session) { instance_double(SpeechService::Session, write_audio: true, stop: true, cancel: true, idle?: false, stopped?: false) }

  before do
    allow(SpeechService::Client).to receive(:start_live_stt).and_return(session)
  end

  it "rejects users without speech create permission" do
    stub_connection current_user: user

    subscribe

    expect(subscription).to be_rejected
  end

  context "with speech create permission" do
    before do
      grant_permissions(user, "speech", "create")
      stub_connection current_user: user
    end

    it "subscribes and starts a live Azure session" do
      subscribe(language: "en-US")

      expect(subscription).to be_confirmed
      expect(subscription).to have_stream_from("speech_live_user_#{user.id}")
      expect(SpeechService::Client).to have_received(:start_live_stt).with(
        hash_including(language: "en-US", custom_vocabulary: array_including("AtomicOS", "latest version"))
      )
    end

    it "forwards base64 audio to the session" do
      subscribe
      perform :audio, chunk: Base64.strict_encode64("pcm")

      expect(session).to have_received(:write_audio).with("pcm")
    end

    it "stops the Azure session on stop" do
      subscribe
      perform :stop

      expect(session).to have_received(:stop)
    end

    it "immediately cancels the session on cancel" do
      subscribe
      perform :cancel

      expect(session).to have_received(:cancel)
    end

    it "stops the Azure session on unsubscribe" do
      subscribe
      unsubscribe

      expect(session).to have_received(:stop)
    end

    it "broadcasts transcripts in the channel message envelope" do
      on_event = nil
      allow(SpeechService::Client).to receive(:start_live_stt) do |**kwargs|
        on_event = kwargs[:on_event]
        session
      end

      subscribe

      expect {
        on_event.call(type: "partial", text: "hello")
      }.to have_broadcasted_to("speech_live_user_#{user.id}").with(
        type: "message",
        message: "hello",
        data: { type: "partial", text: "hello" }
      )
    end

    it "broadcasts localized errors in the channel message envelope" do
      on_event = nil
      allow(SpeechService::Client).to receive(:start_live_stt) do |**kwargs|
        on_event = kwargs[:on_event]
        session
      end

      subscribe

      expect {
        on_event.call(type: "error", error: "Live transcription is not configured")
      }.to have_broadcasted_to("speech_live_user_#{user.id}").with(
        type: "message",
        message: "Live transcription is not configured",
        data: { type: "error", error: "Live transcription is not configured" }
      )
    end

    it "records a transcribe ai_runs row for the live session" do
      subscribe(language: "en-US")

      run = Ai::Run.where(feature: AiConstants::RunFeature::TRANSCRIBE).last
      expect(run).to be_present
      expect(run.user).to eq(user)
      expect(run.status).to eq(AiConstants::RunStatus::PROCESSING)

      unsubscribe

      expect(run.reload.status).to eq(AiConstants::RunStatus::COMPLETED)
    end

    it "accumulates audio seconds and transcript chars into the run" do
      on_event = nil
      allow(SpeechService::Client).to receive(:start_live_stt) do |**kwargs|
        on_event = kwargs[:on_event]
        session
      end

      subscribe
      perform :audio, chunk: Base64.strict_encode64("x" * 32_000)
      on_event.call(type: "final", text: "hello world")
      unsubscribe

      run = Ai::Run.where(feature: AiConstants::RunFeature::TRANSCRIBE).last.reload
      expect(run.metadata.audio_seconds).to eq(1.0)
      expect(run.output_chars).to eq("hello world".length)
    end

    it "pauses idle sessions without closing the subscription and revives on the next audio chunk" do
      first_session = instance_double(SpeechService::GeminiSession, write_audio: true, stop: true, idle?: true, stopped?: false)
      second_session = instance_double(SpeechService::GeminiSession, write_audio: true, stop: true, idle?: false, stopped?: false)
      allow(SpeechService::Client).to receive(:start_live_stt).and_return(first_session, second_session)

      subscribe(language: "en-US")
      subscription.send(:pause_idle_session)

      expect(first_session).to have_received(:stop).once

      perform :audio, chunk: Base64.strict_encode64("pcm-resumed")

      expect(SpeechService::Client).to have_received(:start_live_stt).twice
      expect(second_session).to have_received(:write_audio).with("pcm-resumed")
    end

    it "revives automatically if the upstream session stopped unexpectedly" do
      stopped_session = instance_double(SpeechService::GeminiSession, write_audio: true, stop: true, idle?: false, stopped?: true)
      fresh_session = instance_double(SpeechService::GeminiSession, write_audio: true, stop: true, idle?: false, stopped?: false)
      allow(SpeechService::Client).to receive(:start_live_stt).and_return(stopped_session, fresh_session)

      subscribe(language: "en-US")
      perform :audio, chunk: Base64.strict_encode64("pcm-after-stop")

      expect(SpeechService::Client).to have_received(:start_live_stt).twice
      expect(fresh_session).to have_received(:write_audio).with("pcm-after-stop")
    end

    it "scopes the stream by validated session_id when provided" do
      subscribe(language: "en-US", session_id: "meet_2-abc")

      expect(subscription).to have_stream_from("speech_live_user_#{user.id}_meet_2-abc")
    end
  end
end
