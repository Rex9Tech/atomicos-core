# frozen_string_literal: true

require "rails_helper"

RSpec.describe Current do
  after { described_class.reset }

  it "stores and resets auditor and timezone thread-locally" do
    user = build(:user)
    described_class.auditor = user
    described_class.timezone = "Asia/Yangon"

    expect(described_class.auditor).to eq(user)
    expect(described_class.timezone).to eq("Asia/Yangon")

    described_class.reset
    expect(described_class.auditor).to be_nil
    expect(described_class.timezone).to be_nil
  end
end
