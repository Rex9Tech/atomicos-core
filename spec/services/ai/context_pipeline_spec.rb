# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::ContextPipeline do
  let(:user) { create(:user) }

  describe ".build_context" do
    it "combines outputs from multiple context providers and isolates failures" do
      healthy_provider = instance_double("HealthyProvider")
      broken_provider = instance_double("BrokenProvider")

      allow(healthy_provider).to receive(:fetch).and_return("Google Drive notes: Q3 forecast doc")
      allow(broken_provider).to receive(:fetch).and_raise(StandardError, "MCP timeout")

      result = described_class.build_context(
        user: user,
        query: "Q3 forecast",
        providers: [ healthy_provider, broken_provider ]
      )

      expect(result).to eq("Google Drive notes: Q3 forecast doc")
    end

    it "returns nil when user is missing" do
      expect(described_class.build_context(user: nil, query: "test")).to be_nil
    end
  end
end
