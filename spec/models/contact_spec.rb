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

  it "allows email-less voice/speaker contacts when display_name is present and tracks voice profiles" do
    voice_contact = described_class.create!(user: owner, display_name: "Kyaw Kyaw", voice_sample: "bXAz")
    expect(voice_contact.email).to be_nil
    expect(voice_contact.has_voice_profile?).to be(true)

    second_voice = described_class.create!(user: owner, display_name: "Su Su")
    expect(second_voice.email).to be_nil
    expect(second_voice.has_voice_profile?).to be(false)

    invalid = described_class.new(user: owner, email: nil, display_name: nil)
    expect(invalid).not_to be_valid
  end

  it "prefers a confirmed linked_user voice_sample over the local contact voice_sample" do
    registered = create(:user, email: "casca_voice@example.com", name: "Casca", confirmed_at: Time.current, voice_sample: "dXNlcl9jbGlw")
    contact = described_class.create!(
      user: owner,
      linked_user: registered,
      email: "casca_voice@example.com",
      display_name: "Casca Local",
      voice_sample: "bG9jYWxfY2xpcA=="
    )

    expect(contact.resolved_voice_sample).to eq("dXNlcl9jbGlw")
    expect(contact.has_voice_profile?).to be(true)

    registered.discard!
    expect(contact.reload.resolved_voice_sample).to eq("bG9jYWxfY2xpcA==")
  end
end
