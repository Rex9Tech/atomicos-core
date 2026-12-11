# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::RecapService do
  let(:user) { create(:user) }

  it "aggregates meetings, minutes, busiest weekday, unique people, top keywords, and top neuron" do
    work = Category.create!(user: user, name: "Work", slug: "work")
    now = Time.current.utc.change(hour: 10, min: 0)

    user.atoms.create!(
      title: "Product Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      duration_secs: 1800,
      category: work,
      keywords: [ "roadmap", "launch" ],
      entities: { "people" => [ "Sarah", "Alex" ], "organizations" => [ "Acme" ] },
      meeting_started_at: now,
      created_at: now
    )
    user.atoms.create!(
      title: "Design Critique",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      duration_secs: 2400,
      category: work,
      keywords: [ "roadmap", "design" ],
      entities: { "people" => [ "Sarah", "Mina" ], "organizations" => [ "Acme" ] },
      meeting_started_at: now,
      created_at: now
    )
    user.atoms.create!(
      title: "Quick Thought",
      source: AtomConstants::Source::NOTE,
      status: AtomConstants::Status::COMPLETED,
      note: "Ship checklist by Friday",
      created_at: now
    )

    recap = described_class.build(user: user, period: "week")

    expect(recap[:period]).to eq("week")
    expect(recap[:atoms_count]).to eq(3)
    expect(recap[:meetings_count]).to eq(2)
    expect(recap[:notes_count]).to eq(1)
    expect(recap[:total_minutes]).to eq(70)
    expect(recap[:busiest_weekday]).to eq(now.utc.strftime("%A"))
    expect(recap[:unique_people_count]).to eq(3)
    expect(recap[:top_people].first).to eq(name: "Sarah", count: 2)
    expect(recap[:top_keywords].first).to eq(name: "roadmap", count: 2)
    expect(recap[:top_neuron]).to include(id: work.id, name: "Work", atoms_count: 2)
  end

  it "omits busiest_weekday when user has only one atom" do
    user.atoms.create!(
      title: "Solo Upload",
      source: AtomConstants::Source::ASSET,
      status: AtomConstants::Status::COMPLETED,
      created_at: Time.current.utc
    )

    recap = described_class.build(user: user, period: "week")

    expect(recap[:atoms_count]).to eq(1)
    expect(recap[:meetings_count]).to eq(0)
    expect(recap[:busiest_weekday]).to be_nil
  end

  it "returns zeroed metrics and fresh_start persona when user has no atoms" do
    recap = described_class.build(user: user, period: "month")

    expect(recap[:atoms_count]).to eq(0)
    expect(recap[:meetings_count]).to eq(0)
    expect(recap[:total_minutes]).to eq(0)
    expect(recap[:busiest_weekday]).to be_nil
    expect(recap[:top_neuron]).to be_nil
    expect(recap[:persona_key]).to eq("fresh_start")
  end

  it "excludes non-meeting docs, generic aliases like bro, auto-generated names, and duplicates per meeting" do
    now = Time.current.utc

    # Uploaded document mentioning many names should not count toward people met.
    user.atoms.create!(
      title: "Story Script PDF",
      source: AtomConstants::Source::ASSET,
      status: AtomConstants::Status::COMPLETED,
      entities: { "people" => %w[Ari Ava Ben Dina] },
      created_at: now
    )

    user.atoms.create!(
      title: "Product Review",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      transcript_segments: [
        { "speaker" => "Blazing Fox", "text" => "Hello" },
        { "speaker" => "Rex", "text" => "Hi there" },
        { "speaker" => "Speaker 1", "text" => "Testing" }
      ],
      entities: { "people" => [ "rex", "bro", "Guest 2", "Mina" ] },
      meeting_started_at: now,
      created_at: now
    )

    recap = described_class.build(user: user, period: "week")

    expect(recap[:unique_people_count]).to eq(2)
    expect(recap[:top_people]).to eq([
      { name: "Mina", count: 1 },
      { name: "Rex", count: 1 }
    ])
  end

  it "prefers verified calendar participants over noisy transcript entities when attached" do
    now = Time.current.utc
    atom = user.atoms.create!(
      title: "Partner Kickoff",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      transcript_segments: [ { "speaker" => "Random Alias", "text" => "Hello" } ],
      entities: { "people" => [ "Random Alias" ] },
      meeting_started_at: now,
      created_at: now
    )
    Contacts::SyncService.attach_to_atom!(
      atom: atom,
      contacts: [
        { email: "casca@example.com", name: "Casca", rsvp_status: "accepted" },
        { email: "guts@example.com", name: "Guts", rsvp_status: "accepted" }
      ]
    )

    recap = described_class.build(user: user, period: "week")

    expect(recap[:unique_people_count]).to eq(2)
    expect(recap[:top_people]).to eq([
      { name: "Casca", count: 1 },
      { name: "Guts", count: 1 }
    ])
  end
end
