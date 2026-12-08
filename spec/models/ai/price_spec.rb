# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::Price, type: :model do
  it "validates presence and non-negative pricing and normalizes currency" do
    price = described_class.new(
      provider: AiConstants::Provider::DEEPSEEK,
      model: "deepseek-chat",
      currency: "  USD ",
      input_cost_per_million: 0.27,
      cached_cost_per_million: 0.07,
      output_cost_per_million: 1.10
    )

    expect(price).to be_valid
    expect(price.currency).to eq("usd")

    price.currency = "   "
    price.valid?
    expect(price.currency).to eq(AiConstants::Pricing::DEFAULT_CURRENCY)

    price.input_cost_per_million = -1
    expect(price).not_to be_valid
  end
end
