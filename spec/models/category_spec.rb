# frozen_string_literal: true

require "rails_helper"

RSpec.describe Category, type: :model do
  let(:user) { create(:user) }

  it "generates unique per-user slugs including Burmese names" do
    first = user.categories.create!(name: "Projects")
    second = user.categories.create!(name: "Projects")
    burmese = user.categories.create!(name: "အလုပ်")

    expect(first.slug).to eq("projects")
    expect(second.slug).to eq("projects-2")
    expect(burmese.slug).to be_present
  end
end
