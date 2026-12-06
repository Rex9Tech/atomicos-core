# frozen_string_literal: true

require "rails_helper"

RSpec.describe CategorySerializer do
  let(:user) { create(:user) }

  it "serializes attributes and kept atoms_count" do
    category = user.categories.create!(name: "Clients", position: 1)
    user.atoms.create!(title: "Client A", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED, category: category)

    attrs = described_class.new(category).serializable_hash[:data][:attributes]
    expect(attrs[:name]).to eq("Clients")
    expect(attrs[:atoms_count]).to eq(1)
  end
end
