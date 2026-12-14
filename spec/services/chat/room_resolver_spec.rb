# frozen_string_literal: true

require "rails_helper"

RSpec.describe Chat::RoomResolver do
  let(:user) { create(:user) }
  let!(:space) { user.categories.create!(name: "Product") }

  it "creates multiple independent threads in the same Space when create_new is true" do
    first = described_class.resolve!(user: user, category_id: space.id, title: "Thread 1", create_new: true)
    second = described_class.resolve!(user: user, category_id: space.id, title: "Thread 2", create_new: true)

    expect(first.id).not_to eq(second.id)
    expect(first.category_id).to eq(space.id)
    expect(second.category_id).to eq(space.id)
    expect(user.rooms.kept.where(category_id: space.id).count).to eq(2)
  end

  it "reuses an existing topic_key room and infers Space from contact interactions" do
    contact = user.contacts.create!(email: "harris@example.com", display_name: "Harris")
    atom = user.atoms.create!(
      title: "Product Sync with Harris",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      category: space
    )
    atom.atom_contacts.create!(contact: contact)

    first = described_class.resolve!(
      user: user,
      contact_name: "Harris",
      topic_key: "contact:harris@example.com",
      title: "Harris"
    )
    expect(first.category_id).to eq(space.id)
    expect(first.metadata["topic_key"]).to eq("contact:harris@example.com")

    reused = described_class.resolve!(
      user: user,
      contact_name: "Harris",
      topic_key: "contact:harris@example.com",
      title: "Harris"
    )
    expect(reused.id).to eq(first.id)
  end

  it "infers Space from atom_id when creating a topic thread" do
    atom = user.atoms.create!(
      title: "Roadmap Review",
      source: AtomConstants::Source::NOTE,
      status: AtomConstants::Status::COMPLETED,
      category: space
    )

    room = described_class.resolve!(
      user: user,
      atom_id: atom.id,
      topic_key: "atom:#{atom.id}",
      title: atom.title
    )
    expect(room.category_id).to eq(space.id)
    expect(room.title).to eq("Roadmap Review")
  end

  it "routes General Space threads with nil category_id and resumes General rooms seamlessly" do
    general = user.general_category || user.categories.create!(name: "General", slug: "general")
    room = described_class.resolve!(user: user, category_id: general.id, title: "General Scratch", create_new: true)

    expect(room.category_id).to be_nil

    resumed = described_class.resolve!(user: user, category_id: general.id)
    expect(resumed.id).to eq(room.id)
  end
end
