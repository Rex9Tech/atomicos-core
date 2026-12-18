# frozen_string_literal: true

require "rails_helper"

RSpec.describe SpeechService::GeminiSession do
  let(:events) { [] }

  before { stub_const("AppConfig::GEMINI_API_KEY", "test-gemini-key") }

  def build_mock_socket
    socket = instance_double("MockWebSocket", send: true, close: true)
    allow(socket).to receive(:on)
    socket
  end

  describe "seamless upstream WebSocket rotation" do
    it "rotates to a fresh upstream socket when MAX_SESSION_SECONDS is reached without dropping audio" do
      allow(SpeechConstants::Live).to receive(:max_session_seconds).and_return(10)
      first_socket = build_mock_socket
      second_socket = build_mock_socket
      sockets = [ first_socket, second_socket ]

      session = described_class.new(language: "en-US", on_event: ->(event) { events << event })
      allow(session).to receive(:open_socket) { sockets.shift || build_mock_socket }

      clock = 0.0
      allow(session).to receive(:monotonic_now) { clock }

      session.start
      session.mark_open
      session.write_audio("pcm-chunk-1")
      expect(first_socket).to have_received(:send).with(include("mediaChunks")).once

      clock = 11.0
      session.write_audio("pcm-chunk-2")
      session.wait_for_rotation

      expect(first_socket).to have_received(:send).with(include("audioStreamEnd")).once
      expect(first_socket).to have_received(:close).once

      session.mark_open
      expect(second_socket).to have_received(:send).with(include("setup")).once
      expect(second_socket).to have_received(:send).with(include("mediaChunks")).once
      expect(events.select { |e| e[:type] == SpeechConstants::Live::TYPE_ERROR }).to be_empty
    end

    it "reconnects automatically on unexpected socket close before exhausting retries" do
      first_socket = build_mock_socket
      second_socket = build_mock_socket
      sockets = [ first_socket, second_socket ]

      session = described_class.new(language: "en-US", on_event: ->(event) { events << event })
      allow(session).to receive(:open_socket) { sockets.shift || build_mock_socket }

      session.start
      session.mark_open
      session.send(:handle_socket_close, double(code: 1006, reason: "unexpected"))

      expect(first_socket).to have_received(:close).once
      session.mark_open
      expect(second_socket).to have_received(:send).with(include("setup")).once
      expect(events.select { |e| e[:type] == SpeechConstants::Live::TYPE_ERROR }).to be_empty
    end

    it "activates setup even if open callback fires before @socket assignment during rotation" do
      allow(SpeechConstants::Live).to receive(:max_session_seconds).and_return(10)
      first_socket = build_mock_socket
      second_socket = build_mock_socket
      sockets = [ first_socket, second_socket ]

      session = described_class.new(language: "en-US", on_event: ->(event) { events << event })
      allow(session).to receive(:open_socket) do
        sock = sockets.shift || build_mock_socket
        session.send(:handle_socket_open_for, sock) if sock == second_socket
        sock
      end

      clock = 0.0
      allow(session).to receive(:monotonic_now) { clock }

      session.start
      session.mark_open
      session.write_audio("pcm-chunk-1")

      clock = 11.0
      session.write_audio("pcm-chunk-2")
      session.wait_for_rotation

      expect(second_socket).to have_received(:send).with(include("setup")).once
      expect(second_socket).to have_received(:send).with(include("mediaChunks")).once
      expect(events.select { |e| e[:type] == SpeechConstants::Live::TYPE_ERROR }).to be_empty
    end

    it "ignores stale socket errors and closes from previous rotated sockets" do
      allow(SpeechConstants::Live).to receive(:max_session_seconds).and_return(10)
      first_socket = build_mock_socket
      second_socket = build_mock_socket
      sockets = [ first_socket, second_socket ]

      session = described_class.new(language: "en-US", on_event: ->(event) { events << event })
      allow(session).to receive(:open_socket) { sockets.shift || build_mock_socket }

      clock = 0.0
      allow(session).to receive(:monotonic_now) { clock }

      session.start
      session.mark_open
      clock = 11.0
      session.write_audio("pcm-chunk-2")
      session.wait_for_rotation
      session.mark_open

      # Delayed error/close on first_socket must not stop or emit error.
      session.send(:handle_socket_error_for, first_socket, "stale EOF")
      session.send(:handle_socket_close_for, first_socket, double(code: 1000, reason: "old"))
      expect(events.select { |e| e[:type] == SpeechConstants::Live::TYPE_ERROR }).to be_empty
    end

    it "recovers transparently when write_audio encounters a broken socket" do
      first_socket = build_mock_socket
      second_socket = build_mock_socket
      sockets = [ first_socket, second_socket ]

      session = described_class.new(language: "en-US", on_event: ->(event) { events << event })
      allow(session).to receive(:open_socket) { sockets.shift || build_mock_socket }

      session.start
      session.mark_open

      allow(first_socket).to receive(:send).with(include("mediaChunks")).and_raise(IOError, "broken pipe")
      session.write_audio("pcm-chunk-lost-pipe")
      session.wait_for_rotation
      session.mark_open

      expect(second_socket).to have_received(:send).with(include("setup")).once
      expect(second_socket).to have_received(:send).with(include("mediaChunks")).once
      expect(events.select { |e| e[:type] == SpeechConstants::Live::TYPE_ERROR }).to be_empty
    end

    it "includes generationConfig.responseModalities TEXT in the live setup payload" do
      session = described_class.new(language: "en-US", on_event: ->(event) { events << event })
      payload = JSON.parse(session.send(:setup_message))

      expect(payload.dig("setup", "generationConfig", "responseModalities")).to eq([ "TEXT" ])
    end

    it "retries transient open_socket failures during rotation without dropping the session" do
      allow(SpeechConstants::Live).to receive(:max_session_seconds).and_return(10)
      first_socket = build_mock_socket
      second_socket = build_mock_socket
      attempt = 0

      session = described_class.new(language: "en-US", on_event: ->(event) { events << event })
      allow(session).to receive(:sleep)
      allow(session).to receive(:open_socket) do
        attempt += 1
        raise IOError, "temporary TLS reset" if attempt == 2
        attempt == 1 ? first_socket : second_socket
      end

      clock = 0.0
      allow(session).to receive(:monotonic_now) { clock }

      session.start
      session.mark_open
      clock = 11.0
      session.write_audio("pcm-chunk-retry")
      session.wait_for_rotation
      session.mark_open

      expect(attempt).to eq(3)
      expect(session.stopped?).to be(false)
      expect(second_socket).to have_received(:send).with(include("setup")).once
      expect(second_socket).to have_received(:send).with(include("mediaChunks")).once
      expect(events.select { |e| e[:type] == SpeechConstants::Live::TYPE_ERROR }).to be_empty
    end

    it "rotates when active audio receives no upstream transcript response for SILENT_STALL_SECONDS" do
      allow(SpeechConstants::Live).to receive(:max_session_seconds).and_return(480)
      first_socket = build_mock_socket
      second_socket = build_mock_socket
      sockets = [ first_socket, second_socket ]

      session = described_class.new(language: "en-US", on_event: ->(event) { events << event })
      allow(session).to receive(:open_socket) { sockets.shift || build_mock_socket }

      clock = 0.0
      allow(session).to receive(:monotonic_now) { clock }

      session.start
      session.mark_open
      session.write_audio("pcm-chunk-1")

      clock = described_class::SILENT_STALL_SECONDS + 1.0
      session.write_audio("pcm-chunk-stalled")
      session.wait_for_rotation
      session.mark_open

      expect(first_socket).to have_received(:close).once
      expect(second_socket).to have_received(:send).with(include("setup")).once
      expect(second_socket).to have_received(:send).with(include("mediaChunks")).once
      expect(events.select { |e| e[:type] == SpeechConstants::Live::TYPE_ERROR }).to be_empty
    end
  end

  describe "MMI language setup and immediate cancel" do
    it "configures bilingual languageCodes and customVocabulary in setup payload" do
      session = described_class.new(
        language: "my-MM",
        custom_vocabulary: %w[AtomicOS Hysan],
        on_event: ->(event) { events << event }
      )
      payload = JSON.parse(session.send(:setup_message))

      expect(payload.dig("setup", "inputAudioTranscription", "languageCodes")).to eq(%w[my-MM en-US])
      expect(payload.dig("setup", "inputAudioTranscription", "customVocabulary")).to eq(%w[AtomicOS Hysan])
    end

    it "aborts immediately on cancel without sending audioStreamEnd or pumping silence" do
      socket = build_mock_socket
      session = described_class.new(language: "en-US", on_event: ->(event) { events << event }, socket: socket)
      session.mark_open
      session.write_audio("pcm-chunk")

      expect(session).not_to receive(:flush_pending_turn)
      session.cancel

      expect(session.stopped?).to be(true)
      expect(socket).not_to have_received(:send).with(include("audioStreamEnd"))
      expect(socket).to have_received(:close).once
    end
  end
end
