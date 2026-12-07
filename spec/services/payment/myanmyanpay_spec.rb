# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payment::Providers::Myanmyanpay do
  let(:provider_name) { PaymentConstants::Provider::MYANMYANPAY }
  let(:secret) { "mmpay_test_secret_key" }
  let(:nonce) { "1733370000000" }
  let(:payload_hash) do
    {
      "orderId" => "AZ-TEST1234",
      "transactionRefId" => "TX-REF-999",
      "status" => "SUCCESS",
      "amount" => 15_000,
      "currency" => "MMK"
    }
  end
  let(:raw_body) { JSON.generate(payload_hash) }
  let(:valid_signature) { OpenSSL::HMAC.hexdigest("SHA256", secret, "#{nonce}.#{raw_body}") }

  before do
    stub_const("AppConfig::MMPAY_SECRET_KEY", secret)
    stub_const("AppConfig::MMPAY_PUBLISHABLE_KEY", "pk_test_123")
    Payment::Providers::Client.reset_providers!
  end

  describe ".verify_webhook via Client" do
    it "verifies a signed payload and returns a normalized WebhookEvent" do
      event = Payment::Providers::Client.verify_webhook(
        raw_body,
        { nonce: nonce, signature: valid_signature },
        provider: provider_name
      )

      expect(event.id).to eq("TX-REF-999")
      expect(event.type).to eq("tx:success")
      expect(event.livemode).to be(false)
      expect(event.payload).to eq(payload_hash)
    end

    it "raises SignatureVerificationError when signature is invalid or missing" do
      expect {
        Payment::Providers::Client.verify_webhook(
          raw_body,
          { nonce: nonce, signature: "bad_sig" },
          provider: provider_name
        )
      }.to raise_error(Payment::Providers::Myanmyanpay::SignatureVerificationError)

      expect {
        Payment::Providers::Client.verify_webhook(
          raw_body,
          { nonce: "", signature: valid_signature },
          provider: provider_name
        )
      }.to raise_error(Payment::Providers::Myanmyanpay::SignatureVerificationError)
    end
  end

  describe ".supported_webhook_event? via Client" do
    it "accepts actionable MyanMyanPay event types and rejects heartbeats/pending" do
      expect(Payment::Providers::Client.supported_webhook_event?("tx:success", provider: provider_name)).to be(true)
      expect(Payment::Providers::Client.supported_webhook_event?("tx:failed", provider: provider_name)).to be(true)
      expect(Payment::Providers::Client.supported_webhook_event?("tx:refunded", provider: provider_name)).to be(true)
      expect(Payment::Providers::Client.supported_webhook_event?("tx:heartbeat", provider: provider_name)).to be(false)
      expect(Payment::Providers::Client.supported_webhook_event?("tx:create", provider: provider_name)).to be(false)
      expect(Payment::Providers::Client.supported_webhook_event?("tx:unknown", provider: provider_name)).to be(false)
    end
  end

  describe ".get_session via Client" do
    let(:user) { create(:user) }
    let(:product) { create(:payment_product, available_on_myanmyanpay: true, mmk_amount: 15_000) }

    it "returns pending status with stored QR inside the resume window" do
      purchase = create(
        :payment_purchase,
        user: user,
        product: product,
        provider: provider_name,
        status: PaymentConstants::PurchaseStatus::PROCESSING,
        unit_amount: 15_000,
        currency: PaymentConstants::Currency::MMK,
        metadata: { "order_id" => "AZ-PENDING1", "qr" => "mmqr://payload" }
      )

      result = Payment::Providers::Client.get_session("AZ-PENDING1", provider: provider_name)

      expect(result[:status]).to eq("pending")
      expect(result[:purchase_id]).to eq(purchase.id)
      expect(result[:qr]).to eq("mmqr://payload")
      expect(result[:currency]).to eq("MMK")
    end

    it "returns succeeded without QR once paid" do
      create(
        :payment_purchase,
        user: user,
        product: product,
        provider: provider_name,
        status: PaymentConstants::PurchaseStatus::SUCCEEDED,
        unit_amount: 15_000,
        currency: PaymentConstants::Currency::MMK,
        paid_at: Time.current,
        metadata: { "order_id" => "AZ-PAID1", "qr" => "mmqr://payload" }
      )

      result = Payment::Providers::Client.get_session("AZ-PAID1", provider: provider_name)

      expect(result[:status]).to eq("succeeded")
      expect(result[:qr]).to be_nil
    end

    it "returns expired when resume window has elapsed" do
      create(
        :payment_purchase,
        user: user,
        product: product,
        provider: provider_name,
        status: PaymentConstants::PurchaseStatus::PROCESSING,
        unit_amount: 15_000,
        currency: PaymentConstants::Currency::MMK,
        created_at: 20.minutes.ago,
        metadata: { "order_id" => "AZ-EXP1", "qr" => "mmqr://payload" }
      )

      result = Payment::Providers::Client.get_session("AZ-EXP1", provider: provider_name)

      expect(result[:status]).to eq("expired")
      expect(result[:qr]).to be_nil
    end

    it "returns an error hash when session is not found" do
      result = Payment::Providers::Client.get_session("AZ-MISSING", provider: provider_name)

      expect(result[:error]).to eq(MessageService::Payment.t(MessageService::Payment::SESSION_NOT_FOUND))
    end
  end

  describe ".create_checkout_session guards via Client" do
    let(:user) { create(:user) }

    it "rejects checkout when MyanMyanPay is disabled in settings" do
      create(:setting, :public_setting, :boolean_setting, key: SettingConstants::Keys::PAYMENT_MYANMYANPAY_ENABLED, category: SettingConstants::Category::PAYMENT, value: "false", default_value: "true")
      product = create(:payment_product, available_on_myanmyanpay: true, mmk_amount: 15_000)

      result = Payment::Providers::Client.create_checkout_session(
        provider: provider_name,
        user_id: user.id,
        product_id: product.id
      )

      expect(result[:error]).to eq("MyanMyanPay is currently disabled.")
    end

    it "rejects checkout when product is not available on MyanMyanPay" do
      create(:setting, :public_setting, :boolean_setting, key: SettingConstants::Keys::PAYMENT_MYANMYANPAY_ENABLED, category: SettingConstants::Category::PAYMENT, value: "true", default_value: "true")
      product = create(:payment_product, available_on_myanmyanpay: false)

      result = Payment::Providers::Client.create_checkout_session(
        provider: provider_name,
        user_id: user.id,
        product_id: product.id
      )

      expect(result[:error]).to eq("This product is not available via MyanMyanPay.")
    end
  end
end
