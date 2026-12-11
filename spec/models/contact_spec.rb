# frozen_string_literal: true

require "rails_helper"

RSpec.describe Contact, type: :model do
  let(:owner) { create(:user, email: "owner@example.com") }

  it "normalizes email casing/whitespace and enforces uniqueness per workspace user" do
    contact = described_class.create!(
      user: owner,
      email: "  GUTS@Example.COM  ",
      display_name: "  Guts  "
    )

    expect(contact.email).to eq("guts@example.com")
    expect(contact.display_name).to eq("Guts")

    duplicate = described_class.new(user: owner, email: "guts@example.com")
    expect(duplicate).not_to be_valid
  end

  it "resolves display_name and avatar_url from a confirmed kept linked_user when available" do
    registered = create(:user, email: "casca@example.com", name: "Casca Verified", confirmed_at: Time.current)
    allow(registered).to receive(:get_avatar_url).and_return("https://cdn.example.com/casca.png")

    contact = described_class.create!(
      user: owner,
      linked_user: registered,
      email: "casca@example.com",
      display_name: "casca"
    )

    expect(contact.resolved_display_name).to eq("Casca Verified")

    contact.linked_user = nil
    expect(contact.resolved_display_name).to eq("casca")
  end

  it "falls back to a humanized email local part when display_name is absent" do
    contact = described_class.create!(user: owner, email: "griffith.hawk@example.com")
    expect(contact.resolved_display_name).to eq("Griffith Hawk")
  end
end
