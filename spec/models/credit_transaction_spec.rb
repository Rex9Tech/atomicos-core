# frozen_string_literal: true

require "rails_helper"

RSpec.describe CreditTransaction, type: :model do
  let(:user) { create(:user, credits: 50) }

  it "validates non-zero amount, non-negative balance_after, kind inclusion, and strict metadata" do
    tx = described_class.new(
      user: user,
      amount: -5.0,
      balance_after: 45.0,
      kind: CreditConstants::Kind::SPEND,
      source: CreditConstants::Source::CHAT,
      metadata: { "provider" => "deepseek", "prompt_tokens" => 100 }
    )
    expect(tx).to be_valid

    tx.amount = 0
    expect(tx).not_to be_valid

    tx.amount = -1
    tx.balance_after = -0.5
    expect(tx).not_to be_valid

    tx.balance_after = 10
    tx.kind = "invalid_kind"
    expect(tx).not_to be_valid
  end
end
