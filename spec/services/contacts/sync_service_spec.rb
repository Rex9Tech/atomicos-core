# frozen_string_literal: true

require "rails_helper"

RSpec.describe Contacts::SyncService do
  include ActiveJob::TestHelper

  let(:owner) { create(:user, email: "rex@example.com", confirmed_at: Time.current) }
  let(:atom) do
    owner.atoms.create!(
      title: "Product Roadmap",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      meeting_started_at: 1.hour.ago
    )
  end

  it "attaches calendar contacts, skips current user/owner, links confirmed AtomicOS users, and keeps unlinked contacts private" do
    confirmed_user = create(:user, email: "guts@example.com", name: "Guts Band", confirmed_at: Time.current)
    unconfirmed_user = create(:user, email: "pending@example.com", name: "Pending User", confirmed_at: nil)

    atom_contacts = described_class.attach_to_atom!(
      atom: atom,
      contacts: [
        { email: "rex@example.com", name: "Rex", rsvp_status: "accepted", is_current_user: false },
        { email: "self@example.com", name: "Self", rsvp_status: "accepted", is_current_user: true },
        { email: "GUTS@Example.com", name: "guts", rsvp_status: "accepted" },
        { email: unconfirmed_user.email, name: "Pending Invite", rsvp_status: "tentative" },
        { email: "external@partner.io", name: "Partner Guest", rsvp_status: "needs_action" }
      ]
    )

    expect(atom_contacts.size).to eq(3)

    guts_contact = owner.contacts.find_by!(email: "guts@example.com")
    expect(guts_contact.linked_user_id).to eq(confirmed_user.id)
    expect(guts_contact.resolved_display_name).to eq("Guts Band")

    pending_contact = owner.contacts.find_by!(email: "pending@example.com")
    expect(pending_contact.linked_user_id).to be_nil

    external_contact = owner.contacts.find_by!(email: "external@partner.io")
    expect(external_contact.linked_user_id).to be_nil

    expect(confirmed_user.atoms.kept).to be_empty
    expect(atom.reload.participants_count).to eq(4)
  end

  it "retroactively links previously saved contacts once that email confirms on AtomicOS" do
    described_class.attach_to_atom!(
      atom: atom,
      contacts: [ { email: "newjoiner@example.com", name: "New Joiner", rsvp_status: "accepted" } ]
    )

    contact = owner.contacts.find_by!(email: "newjoiner@example.com")
    expect(contact.linked_user_id).to be_nil

    late_user = create(:user, email: "newjoiner@example.com", name: "Joiner Official", confirmed_at: nil)
    expect(Users::LinkContactsJob).to receive(:perform_later).with(late_user.id).and_call_original

    perform_enqueued_jobs do
      late_user.confirm
    end

    expect(contact.reload.linked_user_id).to eq(late_user.id)
    expect(contact.resolved_display_name).to eq("Joiner Official")
  end

  it "creates email-less contacts from manual speaker assignments, ignores placeholders/owner, and enriches email later from calendar" do
    expect(
      described_class.upsert_from_speaker!(atom: atom, display_name: "Blazing Fox")
    ).to be_nil

    speaker_contact = described_class.upsert_from_speaker!(
      atom: atom,
      display_name: "Htet Aung",
      speaker_label: "Htet Aung"
    )
    expect(speaker_contact).to be_present
    expect(speaker_contact.email).to be_nil
    expect(atom.atom_contacts.find_by!(contact: speaker_contact).speaker_label).to eq("Htet Aung")

    htet_user = create(:user, email: "htet@example.com", name: "Htet Aung", confirmed_at: Time.current)
    described_class.attach_to_atom!(
      atom: atom,
      contacts: [ { email: "htet@example.com", name: "Htet Aung", rsvp_status: "accepted" } ]
    )

    expect(owner.contacts.kept.where("LOWER(display_name) = ?", "htet aung").count).to eq(1)
    expect(speaker_contact.reload.email).to eq("htet@example.com")
    expect(speaker_contact.linked_user_id).to eq(htet_user.id)

    updated_user = create(:user, email: "htet.updated@example.com", name: "Htet Aung", confirmed_at: Time.current)
    updated_contact = described_class.upsert_from_speaker!(
      atom: atom,
      display_name: "Htet Aung",
      email: "htet.updated@example.com",
      speaker_label: "Htet Aung"
    )
    expect(updated_contact.id).to eq(speaker_contact.id)
    expect(updated_contact.reload.email).to eq("htet.updated@example.com")
    expect(updated_contact.linked_user_id).to eq(updated_user.id)
  end
end
