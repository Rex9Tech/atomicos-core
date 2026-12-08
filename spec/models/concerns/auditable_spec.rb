# frozen_string_literal: true

require "rails_helper"

RSpec.describe Auditable, type: :model do
  let(:actor_a) { create(:user) }
  let(:actor_b) { create(:user) }

  after do
    Current.reset
  end

  it "populates created_by_id, updated_by_id, discarded_by_id, and undiscarded_by_id from Current.auditor" do
    Current.auditor = actor_a
    category = Category.create!(name: "Audited Neuron")
    expect(category.created_by_id).to eq(actor_a.id)
    expect(category.updated_by_id).to eq(actor_a.id)

    Current.auditor = actor_b
    category.update!(name: "Updated Neuron")
    expect(category.created_by_id).to eq(actor_a.id)
    expect(category.updated_by_id).to eq(actor_b.id)

    category.discard!
    expect(category.discarded_by_id).to eq(actor_b.id)

    Current.auditor = actor_a
    category.undiscard!
    expect(category.undiscarded_by_id).to eq(actor_a.id)
  end
end
