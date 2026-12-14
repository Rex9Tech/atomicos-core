# frozen_string_literal: true

require "rails_helper"

RSpec.describe "PaymentReturnsController", type: :request do
  describe "GET /payment/mobile-return" do
    it "renders an HTML bounce page pointing to the app deep link on success" do
      get "/payment/mobile-return", params: { status: "success", session_id: "cs_test_123" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.headers["Cache-Control"]).to include("no-store")
      expected_url = "#{AppConfig::APP_DEEP_LINK_SCHEME}://payment?session_id=cs_test_123&amp;status=success"
      expect(response.body).to include(expected_url)
      expect(response.body).to include("Payment confirmed")
    end

    it "sanitizes unsafe session_id characters and falls back to cancel status" do
      get "/payment/mobile-return", params: {
        status: "unexpected",
        session_id: "<script>alert(1)</script>"
      }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("#{AppConfig::APP_DEEP_LINK_SCHEME}://payment?status=cancel")
      expect(response.body).not_to include("<script>alert(1)</script>")
      expect(response.body).to include("Checkout canceled")
    end
  end
end
