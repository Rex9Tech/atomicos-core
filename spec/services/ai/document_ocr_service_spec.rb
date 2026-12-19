# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::DocumentOcrService do
  describe ".extract" do
    let(:user) { create(:user) }

    before do
      user.update!(credits: 10.0)
      stub_const("AppConfig::GEMINI_API_KEY", "test-key")
      stub_const("AppConfig::GEMINI_BASE_URL", "https://generativelanguage.googleapis.com")
      allow(SettingService).to receive(:get).and_call_original
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_GEMINI_MODEL).and_return("gemini-3.8-flash")
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_GEMINI_BASE_URL).and_return("https://generativelanguage.googleapis.com/v1beta/openai")
    end

    it "uses the native Gemini base URL (not OpenAI-compat URL), records an OCR Ai::Run, and charges credits" do
      captured_uri = nil
      http_double = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new) do |host, port|
        captured_uri = [ host, port ]
        http_double
      end
      allow(http_double).to receive(:use_ssl=)
      allow(http_double).to receive(:open_timeout=)
      allow(http_double).to receive(:read_timeout=)

      captured_path = nil
      allow(Net::HTTP::Post).to receive(:new) do |request_uri|
        captured_path = request_uri
        instance_double(Net::HTTP::Post, "[]=" => nil, "body=" => nil)
      end

      response_body = {
        candidates: [ { content: { parts: [ { text: "Invoice total: $420" } ] } } ],
        usageMetadata: { promptTokenCount: 2_000, candidatesTokenCount: 100, totalTokenCount: 2_100 }
      }.to_json
      allow(http_double).to receive(:request).and_return(
        instance_double(Net::HTTPResponse, code: "200", body: response_body)
      )

      Tempfile.create([ "scan", ".png" ]) do |file|
        file.binmode
        file.write("PNGDATA")
        file.flush

        result = described_class.extract(
          path: file.path,
          extension: "png",
          user: user,
          metadata: { AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::ATTACHMENT_OCR }
        )

        expect(result).to eq("Invoice total: $420")
      end

      expect(captured_path).to start_with("/v1beta/models/gemini-3.8-flash:generateContent?")
      expect(captured_path).not_to include("/openai/")

      run = Ai::Run.find_by!(feature: AiConstants::RunFeature::OCR)
      expect(run.model).to eq("gemini-3.8-flash")
      expect(run.prompt_tokens).to eq(2_000)
      expect(run.completion_tokens).to eq(100)
      expect(run.cost.to_f).to be > 0
      expect(user.reload.credits.to_f).to be < 10.0
    end
  end
end
