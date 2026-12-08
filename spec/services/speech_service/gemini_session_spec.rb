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
  end
end
