# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::MemoryRetriever do
  let(:user) { create(:user) }

  describe ".build_toon_context" do
    it "returns nil when user is nil or has no atoms" do
      expect(described_class.build_toon_context(user: nil, query: "ManU")).to be_nil
      expect(described_class.build_toon_context(user: user, query: "ManU")).to be_nil
    end

    it "retrieves matching atoms by keyword/search_vector and encodes strictly as a TOON block" do
      atom = Atom.create!(
        user: user,
        title: "Football Sync",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        summary_blocks: [ { "type" => "markdown", "content" => "ManU lost again despite strong midfield." } ],
        keywords: [ "ManU", "football" ],
        entities: { "people" => [ "Rex" ], "teams" => [ "ManU" ] }
      )

      allow(Ai::ToonService).to receive(:encode).and_call_original

      context = described_class.build_toon_context(user: user, query: "What did we say about ManU?", atom_id: atom.id)

      expect(Ai::ToonService).to have_received(:encode)
      expect(context).to include("```toon")
      expect(context).to include("Football Sync")
    end
  end
end
