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

  it "nullifies category_id on atoms and chat rooms on discard without deleting them" do
    space = user.categories.create!(name: "Hysan")
    atom = user.atoms.create!(
      title: "Architecture Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      category: space
    )
    room = user.rooms.create!(title: "Hysan Sync", category: space)

    space.discard!

    expect(atom.reload.category_id).to be_nil
    expect(atom.discarded?).to be(false)
    expect(room.reload.category_id).to be_nil
    expect(room.discarded?).to be(false)
  end
end
