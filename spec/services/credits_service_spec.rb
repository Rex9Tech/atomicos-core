# frozen_string_literal: true

require "rails_helper"

RSpec.describe CreditsService do
  let!(:user) do
    u = create(:user)
    u.update!(credits: 10.0)
    u
  end

  describe ".round_credits, .initial_free_credits, and .sufficient_credits?" do
    it "rounds accurately and checks credit sufficiency" do
      expect(described_class.round_credits("1.23456")).to eq(BigDecimal("1.2346"))
      expect(described_class.sufficient_credits?(nil)).to be(false)
      expect(described_class.sufficient_credits?(user)).to be(true)

      user.update!(credits: 0)
      expect(described_class.sufficient_credits?(user)).to be(false)
    end

    it "returns configured free credits when enabled and 0 when disabled" do
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::CREDITS_FREE_CREDITS_ENABLED).and_return(true)
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::CREDITS_FREE_CREDITS_AMOUNT).and_return("6.5")
      expect(described_class.initial_free_credits).to eq(BigDecimal("6.5"))

      allow(SettingService).to receive(:get).with(SettingConstants::Keys::CREDITS_FREE_CREDITS_ENABLED).and_return(false)
      expect(described_class.initial_free_credits).to eq(BigDecimal("0"))
    end
  end

  describe ".grant! and .spend!" do
    it "grants positive credits atomically and records a CreditTransaction" do
      balance = nil
      expect do
        balance = described_class.grant!(user: user, amount: 15.25, source: CreditConstants::Source::BACKFILL, metadata: { "note" => "Promo" })
      end.to change(CreditTransaction, :count).by(1)

      expect(balance).to eq(BigDecimal("25.25"))
      expect(CreditTransaction.order(created_at: :desc).where(user: user, source: CreditConstants::Source::BACKFILL).first).to have_attributes(
        kind: CreditConstants::Kind::GRANT,
        amount: BigDecimal("15.25"),
        balance_after: BigDecimal("25.25")
      )
      expect { described_class.grant!(user: user, amount: 0) }.to raise_error(ArgumentError)
    end

    it "spends credits atomically or raises InsufficientCredits without changing balance" do
      balance = described_class.spend!(user: user, amount: 3.5, source: CreditConstants::Source::CHAT)
      expect(balance).to eq(BigDecimal("6.5"))

      expect do
        described_class.spend!(user: user, amount: 100.0, source: CreditConstants::Source::CHAT)
      end.to raise_error(CreditsService::InsufficientCredits)
      expect(user.reload.credits).to eq(BigDecimal("6.5"))
      expect { described_class.spend!(user: user, amount: -1) }.to raise_error(ArgumentError)
    end
  end

  describe ".spend_up_to!" do
    it "caps spend to remaining balance and returns false when balance is zero" do
      expect(described_class.spend_up_to!(user: user, amount: 25.0, source: CreditConstants::Source::MEETING_SUMMARY)).to be(true)
      expect(user.reload.credits).to eq(BigDecimal("0"))
      capped_tx = CreditTransaction.where(user: user, source: CreditConstants::Source::MEETING_SUMMARY).order(created_at: :desc).first
      expect(capped_tx.metadata.capped_to_balance).to be(true)

      expect(described_class.spend_up_to!(user: user, amount: 1.0, source: CreditConstants::Source::CHAT)).to be(false)
      expect(described_class.spend_up_to!(user: nil, amount: 1.0, source: CreditConstants::Source::CHAT)).to be(true)
    end
  end

  describe ".apply_subscription_allowance!" do
    let(:product) { create(:payment_product, credits: 480) }

    it "resets existing credits when rollover is false, stays idempotent on duplicate source, and adds on rollover" do
      source = "sub_period_1"
      balance = described_class.apply_subscription_allowance!(user: user, product: product, source: source, rollover: false)
      expect(balance).to eq(BigDecimal("480"))
      expect(CreditTransaction.exists?(user_id: user.id, source: CreditConstants::Source::SUBSCRIPTION_RESET)).to be(true)

      # Idempotent repeat returns unchanged balance
      expect(described_class.apply_subscription_allowance!(user: user, product: product, source: source, rollover: false)).to eq(BigDecimal("480"))

      # Rollover mode preserves remaining balance
      balance2 = described_class.apply_subscription_allowance!(user: user, product: product, source: "sub_period_2", rollover: true)
      expect(balance2).to eq(BigDecimal("960"))
    end
  end

  describe "usage charging helpers" do
    before do
      allow(SettingService).to receive(:get).and_call_original
      allow(SettingService).to receive(:get).with(SettingConstants::Keys::CREDITS_CREDITS_PER_USD).and_return(30)
    end

    it "charges transcription from USD cost or duration fallback" do
      expect { described_class.charge_transcription(user: user, audio_seconds: 120, cost_usd: 0.1) }
        .to change { user.reload.credits }.by(-BigDecimal("3.0"))

      expect { described_class.charge_transcription(user: user, audio_seconds: 60) }
        .to change { user.reload.credits }.by(-CreditConstants::Pricing::TRANSCRIPTION_CREDITS_PER_MIN)
    end

    it "charges summary and chat from cost_usd, token weight, or defaults" do
      expect { described_class.charge_summary(user: user, prompt_tokens: 0, completion_tokens: 0) }
        .to change { user.reload.credits }.by(-CreditConstants::Pricing::DEFAULT_SUMMARY_CREDITS)

      # 1000 * 0.0000225 + 500 * 0.0001125 = 0.0225 + 0.05625 = 0.07875 -> 0.0788
      expect { described_class.charge_chat(user: user, prompt_tokens: 1_000, completion_tokens: 500) }
        .to change { user.reload.credits }.by(-BigDecimal("0.0788"))
    end

    it "charges diarization, ocr, and tts sources" do
      expect { described_class.charge_diarization(user: user, audio_seconds: 60) }
        .to change { user.reload.credits }.by(-CreditConstants::Pricing::TRANSCRIPTION_CREDITS_PER_MIN)

      expect { described_class.charge_ocr(user: user, cost_usd: 0.01) }
        .to change { user.reload.credits }.by(-BigDecimal("0.3"))

      expect { described_class.charge_tts(user: user, characters: 1_000, cost_usd: 0.015) }
        .to change { user.reload.credits }.by(-BigDecimal("0.45"))
    end
  end
end
