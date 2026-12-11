# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::AutoCategorizer do
  let(:user) { create(:user) }

  describe ".assign!" do
    it "assigns an unassigned atom to the best matching user neuron" do
      engineering = user.categories.create!(name: "Engineering", description: "Backend architecture, APIs, deployments")
      sales = user.categories.create!(name: "Sales", description: "Pipeline, pricing, enterprise deals")

      atom = user.atoms.create!(
        title: "Engineering Roadmap & API Deployment",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        keywords: %w[engineering deployments architecture],
        summary_blocks: [ { "type" => "summary", "text" => "Reviewed Engineering sprint goals and deployment checklist." } ]
      )

      assigned = described_class.assign!(atom)

      expect(assigned).to eq(engineering)
      expect(atom.reload.category_id).to eq(engineering.id)
      expect(sales.atoms.count).to eq(0)
    end

    it "re-assigns an atom from General when a clear custom neuron matches" do
      general = user.categories.create!(name: "General")
      finance = user.categories.create!(name: "Finance", description: "Budget, runway, cashflow")

      atom = user.atoms.create!(
        category: general,
        title: "Q4 Finance Budget Review",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        keywords: %w[finance budget runway]
      )

      assigned = described_class.assign!(atom)

      expect(assigned).to eq(finance)
      expect(atom.reload.category_id).to eq(finance.id)
    end

    it "leaves already categorized non-General atoms untouched" do
      custom = user.categories.create!(name: "Hiring")
      user.categories.create!(name: "Engineering")

      atom = user.atoms.create!(
        category: custom,
        title: "Engineering Interview",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        keywords: %w[engineering]
      )

      expect(described_class.assign!(atom)).to be_nil
      expect(atom.reload.category_id).to eq(custom.id)
    end
  end
end
