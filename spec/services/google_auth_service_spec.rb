# frozen_string_literal: true

require "rails_helper"

RSpec.describe GoogleAuthService do
  describe ".fetch_user_info" do
    it "returns nil for blank tokens" do
      expect(described_class.fetch_user_info(" ")).to be_nil
    end

    it "returns user info directly when tokeninfo endpoint validates the ID token" do
      resp = instance_double(RestClient::Response, body: { email: "ada@example.com", name: "Ada" }.to_json)
      allow(RestClient::Request).to receive(:execute).and_return(resp)

      info = described_class.fetch_user_info("valid_id_token")

      expect(info).to include("email" => "ada@example.com", "name" => "Ada")
      expect(RestClient::Request).to have_received(:execute).once
    end

    it "falls back to userinfo endpoint when tokeninfo raises RestClient::ExceptionWithResponse" do
      err = RestClient::ExceptionWithResponse.new(instance_double(RestClient::Response, body: "Invalid token"))
      userinfo_resp = instance_double(RestClient::Response, body: { email: "bob@example.com" }.to_json)

      allow(RestClient::Request).to receive(:execute).and_invoke(
        ->(**) { raise err },
        ->(**) { userinfo_resp }
      )

      info = described_class.fetch_user_info("access_token_xyz")
      expect(info).to eq("email" => "bob@example.com")
    end

    it "returns nil gracefully when both endpoints fail or return malformed JSON" do
      allow(RestClient::Request).to receive(:execute)
        .and_return(instance_double(RestClient::Response, body: "{invalid-json"))

      expect(described_class.fetch_user_info("broken_token")).to be_nil
    end
  end
end
