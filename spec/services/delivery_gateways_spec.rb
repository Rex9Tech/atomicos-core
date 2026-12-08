# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Delivery Gateways & VideoThumbnailer" do
  describe PushNotiService::OneSignal do
    it "returns disabled hash when OneSignal credentials are blank" do
      stub_const("AppConfig::ONE_SIGNAL_APP_ID", "")
      stub_const("AppConfig::ONE_SIGNAL_API_KEY", "")

      res = described_class.new.send_to_device(subscription_id: "sub_1", title: "Hi", body: "Body")
      expect(res).to eq("disabled" => true)
    end

    it "sends user push payload via RestClient when configured and returns false on error" do
      stub_const("AppConfig::ONE_SIGNAL_APP_ID", "app-id")
      stub_const("AppConfig::ONE_SIGNAL_API_KEY", "api-key")
      allow(SettingService).to receive(:get).and_return("default")

      ok = instance_double(RestClient::Response, body: { "id" => "notif_1" }.to_json)
      allow(RestClient).to receive(:post).and_return(ok)

      service = described_class.new
      res = service.send_to_user(user_id: "u_1", title: "Alert", body: "Check note")
      expect(res).to eq("id" => "notif_1")

      allow(RestClient).to receive(:post).and_raise(RestClient::BadRequest.new)
      expect(service.send_to_segment(segment: "All", title: "Blast", body: "News")).to be(false)
    end
  end

  describe PushNotiService::Client do
    it "delegates send_to_user to OneSignal provider" do
      provider = instance_double(PushNotiService::OneSignal, send_to_user: true)
      allow(described_class).to receive(:provider).and_return(provider)

      expect(described_class.send_to_user(user_id: "u1", title: "Hi", body: "Test")).to be(true)
    end
  end

  describe EmailService::OneSignal do
    it "returns disabled hash when credentials are blank and delivers rendered email when configured" do
      stub_const("AppConfig::ONE_SIGNAL_APP_ID", "")
      stub_const("AppConfig::ONE_SIGNAL_API_KEY", "")
      expect(described_class.new.send_email(to: "a@b.com", subject: "S", body: "<p>B</p>")).to eq("disabled" => true)

      stub_const("AppConfig::ONE_SIGNAL_APP_ID", "app")
      stub_const("AppConfig::ONE_SIGNAL_API_KEY", "key")
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::EMAIL_FROM_ADDRESS).and_return("no-reply@example.com")
      allow(RestClient).to receive(:post).and_return(instance_double(RestClient::Response, body: { "id" => "em_1" }.to_json))

      res = described_class.new.send_email(to: "a@b.com", subject: "Welcome", body: "<html>Hi</html>")
      expect(res).to eq("id" => "em_1")
    end
  end

  describe SocketService::Client do
    it "delegates broadcast and broadcast_to_channel to ActionCable provider" do
      provider = instance_double(SocketService::ActionCable, broadcast: true, broadcast_to_channel: true)
      allow(described_class).to receive(:provider).and_return(provider)

      expect(described_class.broadcast(user_id: "u1", message: "hi")).to be(true)
      expect(described_class.broadcast_to_channel(channel: "custom", message: { ok: true })).to be(true)
    end
  end

  describe MediaService::VideoThumbnailer do
    it "returns output_path when ffmpeg succeeds and raises MediaService::Error when it fails" do
      tmp = Tempfile.new([ "thumb", ".webp" ])
      tmp.write("webpdata")
      tmp.flush

      status_ok = instance_double(Process::Status, success?: true)
      allow(Open3).to receive(:capture3).and_return([ "", "", status_ok ])
      expect(described_class.generate("/tmp/video.mp4", output_path: tmp.path)).to eq(tmp.path)

      status_err = instance_double(Process::Status, success?: false)
      allow(Open3).to receive(:capture3).and_return([ "", "ffmpeg error", status_err ])
      expect { described_class.generate("/tmp/video.mp4", output_path: tmp.path) }
        .to raise_error(MediaService::Error, /Video thumbnail generation failed/)
    ensure
      tmp&.close!
    end
  end
end
