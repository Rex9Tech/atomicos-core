# frozen_string_literal: true

require "rails_helper"

RSpec.describe "SpeechService providers and client" do
  describe SpeechService::Client do
    it "sanitizes Markdown into natural spoken text for TTS" do
      raw = <<~MD
        ### Sprint Goals
        - [x] Ship **Authentication** rewrite
        - Read [the docs](https://example.com/docs) and `config.yml`
        | Owner | Status |
        | --- | --- |
        | Alice | Ready |
      MD

      spoken = described_class.sanitize_for_speech(raw)

      expect(spoken).to include("Sprint Goals.", "Ship Authentication rewrite", "Read the docs and config.yml", "Alice, Ready")
      expect(spoken).not_to include("https://", "**", "```", "| --- |")
    end

    it "reports active live_transcribe_route for gemini, openrouter, and azure" do
      stub_const("AppConfig::SPEECH_STT_PROVIDER", "gemini")
      expect(described_class.live_transcribe_route[:provider]).to eq(AiConstants::Provider::GEMINI)

      stub_const("AppConfig::SPEECH_STT_PROVIDER", "openrouter")
      expect(described_class.live_transcribe_route[:provider]).to eq(AiConstants::Provider::GEMINI)

      stub_const("AppConfig::SPEECH_STT_PROVIDER", "azure")
      expect(described_class.live_transcribe_route[:provider]).to eq(AiConstants::Provider::AZURE)
    end
  end

  describe SpeechService::GeminiSpeech do
    it "returns provider error when API key is blank and starts GeminiSession for live STT" do
      stub_const("AppConfig::GEMINI_API_KEY", "")
      speech = described_class.new
      res = speech.speech_to_text_from_file(audio: Tempfile.new([ "clip", ".wav" ]))
      expect(res[:error]).to be_present

      fake_session = instance_double(SpeechService::GeminiSession, start: true)
      allow(SpeechService::GeminiSession).to receive(:new).and_return(fake_session)
      expect(speech.start_live_stt(language: "en-US", on_event: ->(_) { })).to eq(fake_session)
    end
  end

  describe SpeechService::OpenRouterSpeech do
    it "falls back to GeminiSpeech when OPENROUTER_API_KEY is blank" do
      stub_const("AppConfig::OPENROUTER_API_KEY", "")
      stub_const("AppConfig::GEMINI_API_KEY", "test-gemini-key")
      gemini = instance_double(SpeechService::GeminiSpeech, speech_to_text_from_file: { text: "fallback ok" })
      speech = described_class.new
      allow(speech).to receive(:gemini_provider).and_return(gemini)

      tmp = Tempfile.new([ "clip", ".wav" ])
      expect(speech.speech_to_text_from_file(audio: tmp)).to eq(text: "fallback ok")
    ensure
      tmp&.close!
    end
  end

  describe SpeechService::Session do
    it "emits unconfigured error when AZURE_SPEECH_KEY is blank without socket, and parses live hypothesis/phrase payloads" do
      events = []
      stub_const("AppConfig::AZURE_SPEECH_KEY", "")
      unconfigured = described_class.new(language: "en-US", on_event: ->(ev) { events << ev })
      unconfigured.start
      expect(events.last[:type]).to eq("error")

      socket = double("WebSocket", send: true, close: true)
      stub_const("AppConfig::AZURE_SPEECH_KEY", "az-key")
      events.clear
      session = described_class.new(language: "en-US", on_event: ->(ev) { events << ev }, socket: socket)
      session.start
      session.handle_raw_message("Path:speech.hypothesis\r\nContent-Type:application/json\r\n\r\n{\"Text\":\"hello\"}")
      session.handle_raw_message("Path:speech.phrase\r\nContent-Type:application/json\r\n\r\n{\"DisplayText\":\"Hello world.\"}")

      expect(events).to eq([
        { type: SpeechConstants::Live::TYPE_PARTIAL, text: "hello" },
        { type: SpeechConstants::Live::TYPE_FINAL, text: "Hello world." }
      ])
    end
  end
end
