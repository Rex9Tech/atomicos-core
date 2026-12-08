# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payment::IapService do
  let(:user) { create(:user) }
  let(:play_product) { create(:payment_product, :google_play) }
  let(:app_store_product) { create(:payment_product, :app_store) }

  describe ".verify_and_provision" do
    it "rejects unsupported providers, free products, and non-in-app products" do
      res1 = described_class.verify_and_provision(user: user, product: play_product, provider: "unknown_store")
      expect(res1[:error]).to be_present

      free = create(:payment_product, :free)
      res2 = described_class.verify_and_provision(user: user, product: free, provider: PaymentConstants::Provider::GOOGLE_PLAY)
      expect(res2[:error]).to be_present

      stripe_only = create(:payment_product)
      res3 = described_class.verify_and_provision(user: user, product: stripe_only, provider: PaymentConstants::Provider::APP_STORE)
      expect(res3[:error]).to be_present
    end

    it "rejects mismatched store product availability before calling provider verification" do
      allow(Payment::Providers::Client).to receive(:verify_purchase)

      res = described_class.verify_and_provision(
        user: user,
        product: play_product,
        provider: PaymentConstants::Provider::APP_STORE,
        receipt_data: "rcpt"
      )
      expect(res[:error]).to be_present
      expect(Payment::Providers::Client).not_to have_received(:verify_purchase)
    end

    it "halts when coupon validation fails" do
      allow(CouponService).to receive(:validate).and_return(valid: false, error: "Expired coupon")
      allow(Payment::Providers::Client).to receive(:verify_purchase)

      res = described_class.verify_and_provision(
        user: user,
        product: play_product,
        provider: PaymentConstants::Provider::GOOGLE_PLAY,
        purchase_token: "tok_1",
        coupon_code: "BADCODE"
      )
      expect(res).to eq(error: "Expired coupon", coupon_error: true)
      expect(Payment::Providers::Client).not_to have_received(:verify_purchase)
    end

    it "provisions purchase and applies coupon redemption on success" do
      coupon = create(:payment_coupon, code: "SAVE20")
      purchase = create(:payment_purchase, user: user, product: app_store_product, provider: PaymentConstants::Provider::APP_STORE)
      access = create(:access, user: user, product: app_store_product)

      allow(CouponService).to receive(:validate).and_return(
        valid: true, coupon: coupon, discount_amount: 200, final_amount: 800
      )
      allow(Payment::Providers::Client).to receive(:verify_purchase).and_return(
        verified: true, purchase: purchase, access: access
      )
      allow(CouponService).to receive(:apply_to_checkout!)

      res = described_class.verify_and_provision(
        user: user,
        product: app_store_product,
        provider: PaymentConstants::Provider::APP_STORE,
        receipt_data: "rcpt_ok",
        coupon_code: "SAVE20"
      )

      expect(res[:success]).to be(true)
      expect(res[:verified]).to be(true)
      expect(res[:coupon_code]).to eq("SAVE20")
      expect(res[:final_amount]).to eq(800)
      expect(CouponService).to have_received(:apply_to_checkout!).with(
        user: user, product: app_store_product, coupon: coupon, payment_id: purchase.id, payment_type: :purchase
      )
    end

    it "rescues VerificationError, Providers::Error, and StandardError safely" do
      # Ensure Payment::Providers::Error file defining VerificationError is loaded
      Payment::Providers::Error
      allow(Payment::Providers::Client).to receive(:verify_purchase)
        .and_raise(Payment::Providers::VerificationError, "Receipt forged")
      res = described_class.verify_and_provision(
        user: user, product: play_product, provider: PaymentConstants::Provider::GOOGLE_PLAY, purchase_token: "tok"
      )
      expect(res).to eq(error: "Receipt forged")

      allow(Payment::Providers::Client).to receive(:verify_purchase).and_raise(StandardError, "boom")
      res_err = described_class.verify_and_provision(
        user: user, product: play_product, provider: PaymentConstants::Provider::GOOGLE_PLAY, purchase_token: "tok"
      )
      expect(res_err[:error]).to be_present
    end
  end
end
