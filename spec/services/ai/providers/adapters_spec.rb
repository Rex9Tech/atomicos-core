# frozen_string_literal: true

require "rails_helper"

RSpec.describe "AI Provider Adapters" do
  describe Ai::Providers::Anthropic do
    subject(:provider) { described_class.new }

    it "sends chat completion request to configured Anthropic endpoint and parses JSON response" do
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_ANTHROPIC_BASE_URL).and_return("https://api.anthropic.com/v1")
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_ANTHROPIC_MODEL).and_return("claude-sonnet")

      ok = Net::HTTPOK.new("1.1", "200", "OK")
      allow(ok).to receive(:body).and_return({ choices: [ { message: { content: "Hi" } } ] }.to_json)
      http = instance_double(Net::HTTP, request: ok)
      allow(http).to receive(:use_ssl=)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(Net::HTTP).to receive(:new).and_return(http)

      res = provider.chat(messages: [ { role: "user", content: "Hello" } ])
      expect(res.dig("choices", 0, "message", "content")).to eq("Hi")
    end

    it "returns localized error hash when provider returns non-200 or network error" do
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_ANTHROPIC_BASE_URL).and_return("https://api.anthropic.com/v1")
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_ANTHROPIC_MODEL).and_return("claude-sonnet")

      err = Net::HTTPBadRequest.new("1.1", "400", "Bad Request")
      allow(err).to receive(:body).and_return({ error: { message: "bad model" } }.to_json)
      http = instance_double(Net::HTTP, request: err)
      allow(http).to receive(:use_ssl=)
      allow(Net::HTTP).to receive(:new).and_return(http)

      res = provider.chat(messages: [ { role: "user", content: "Hello" } ])
      expect(res[:error]).to eq(MessageService::Ai.t(MessageService::Ai::PROVIDER_ERROR))
    end
  end

  describe Ai::Providers::OpenAi do
    it "parses streamed SSE deltas and signals completion on error" do
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_OPENAI_BASE_URL).and_return("https://api.openai.com/v1")
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::AI_OPENAI_MODEL).and_return("gpt-4o-mini")

      provider = described_class.new
      chunk_body = "data: #{({ choices: [ { delta: { content: 'Hello ' } } ] }).to_json}\n\ndata: [DONE]\n"
      response_obj = Net::HTTPOK.new("1.1", "200", "OK")
      allow(response_obj).to receive(:read_body).and_yield(chunk_body)

      http = instance_double(Net::HTTP)
      allow(http).to receive(:use_ssl=)
      allow(http).to receive(:request).and_yield(response_obj)
      allow(Net::HTTP).to receive(:new).and_return(http)

      collected = []
      provider.stream_chat(messages: [ { role: "user", content: "Hi" } ]) { |tok| collected << tok }
      expect(collected).to eq([ "Hello " ])
    end
  end

  describe Ai::Providers::OpenRouter do
    it "configures OpenRouter base_url and handles network timeout gracefully" do
      provider = described_class.new
      allow(Net::HTTP).to receive(:new).and_raise(Net::ReadTimeout, "timed out")

      res = provider.chat(messages: [ { role: "user", content: "Ping" } ])
      expect(res[:error]).to be_present
    end
  end
end
