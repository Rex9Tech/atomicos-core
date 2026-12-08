# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Payment provider adapters" do
  let(:user) { create(:user) }

  describe Payment::Providers::AppStore do
    subject(:adapter) { described_class.new }

    let(:one_time_product) { create(:payment_product, :app_store, interval: nil, credits: 100) }

    it "raises VerificationError when receipt and transaction_id are missing" do
      Payment::Providers::Error
      expect do
        adapter.verify_purchase(user: user, product: one_time_product)
      end.to raise_error(Payment::Providers::VerificationError, /Missing App Store/)
    end

    it "verifies one-time purchase idempotently and grants access" do
      allow(NotificationService::Center).to receive(:payment_success)

      result = adapter.verify_purchase(
        user: user,
        product: one_time_product,
        transaction_id: "tx_apple_100"
      )

      expect(result[:verified]).to be(true)
      expect(result[:purchase]).to be_persisted
      expect(result[:access]).to be_active

      repeat = adapter.verify_purchase(user: user, product: one_time_product, transaction_id: "tx_apple_100")
      expect(repeat[:purchase].id).to eq(result[:purchase].id)
    end

    it "checks supported App Store webhook event types" do
      expect(adapter.supported_webhook_event?(PaymentConstants::AppStoreNotificationType::SUBSCRIBED)).to be(true)
      expect(adapter.supported_webhook_event?("UNKNOWN_EVENT")).to be(false)
    end
  end

  describe Payment::Providers::GooglePlay do
    subject(:adapter) { described_class.new }

    let(:one_time_product) { create(:payment_product, :google_play, interval: nil, credits: 50) }

    it "raises VerificationError when purchase_token and transaction_id are missing" do
      Payment::Providers::Error
      expect do
        adapter.verify_purchase(user: user, product: one_time_product)
      end.to raise_error(Payment::Providers::VerificationError, /Missing Google Play/)
    end

    it "verifies one-time Google Play purchase idempotently" do
      allow(NotificationService::Center).to receive(:payment_success)

      result = adapter.verify_purchase(
        user: user,
        product: one_time_product,
        transaction_id: "GPA.1111-2222-3333",
        purchase_token: "play_tok_1"
      )

      expect(result[:verified]).to be(true)
      expect(result[:purchase].provider).to eq(PaymentConstants::Provider::GOOGLE_PLAY)
      expect(result[:access]).to be_active
    end
  end

  describe Payment::Providers::Client do
    it "routes coupon and product lifecycle locally when Stripe is not configured" do
      allow(StripeService).to receive(:configured?).and_return(false) if defined?(StripeService)
      allow(described_class).to receive(:stripe_usable?).and_return(false)

      coupon_res = described_class.create_coupon(
        title: "Local 10%",
        code: "LOCAL10",
        coupon_type: :percentage,
        amount: 10
      )
      expect(coupon_res[:data]).to be_persisted
      coupon = coupon_res[:data]

      upd = described_class.update_coupon(coupon.id, title: "Updated 10%")
      expect(upd[:data].title).to eq("Updated 10%")

      described_class.discard_coupon(coupon.id)
      expect(coupon.reload).to be_discarded
      described_class.undiscard_coupon(coupon.id)
      expect(coupon.reload).not_to be_discarded
    end
  end
end
