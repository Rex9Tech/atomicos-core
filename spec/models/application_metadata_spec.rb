# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplicationMetadata do
  let(:contract_class) do
    Class.new(described_class) do
      attribute :title, :string
      attribute :retries, :integer, default: 2
      attribute :enabled, :boolean, default: false

      def self.name
        "SampleContractMetadata"
      end
    end
  end

  let(:type) { contract_class.to_type }

  before do
    stub_const("SampleContractMetadata", contract_class)
  end

  describe "Type casting, serialization, and change tracking" do
    it "casts hashes, ActionController::Parameters, JSON strings, and invalid inputs safely" do
      expect(type.cast(contract_class.new(title: "Direct"))).to eq("title" => "Direct", "retries" => 2, "enabled" => false)
      expect(type.cast({ title: "Hash", retries: "5", enabled: true })).to eq("title" => "Hash", "retries" => 5, "enabled" => true)
      expect(type.cast(ActionController::Parameters.new(title: "Params"))).to eq("title" => "Params", "retries" => 2, "enabled" => false)
      expect(type.cast('{"title":"Parsed","retries":9}')).to eq("title" => "Parsed", "retries" => 9, "enabled" => false)
      expect(type.cast("{bad json")).to eq("retries" => 2, "enabled" => false)
      expect(type.cast(nil)).to eq("retries" => 2, "enabled" => false)
    end

    it "serializes, deserializes, and detects in-place changes" do
      instance = contract_class.new(title: "One", retries: 3, enabled: true)
      dumped = type.serialize(instance)
      expect(JSON.parse(dumped)).to eq("title" => "One", "retries" => 3, "enabled" => true)
      expect(type.deserialize(dumped)).to eq(instance)
      expect(type.changed_in_place?(dumped, instance)).to be(false)
      instance.title = "Two"
      expect(type.changed_in_place?(dumped, instance)).to be(true)
    end

    it "ignores PostgreSQL jsonb whitespace and key ordering in changed_in_place?" do
      pg_jsonb = '{"enabled": true, "retries": 3, "title": "One"}'
      deserialized = type.deserialize(pg_jsonb)

      expect(type.changed_in_place?(pg_jsonb, deserialized)).to be(false)

      deserialized.title = "Two"
      expect(type.changed_in_place?(pg_jsonb, deserialized)).to be(true)
    end
  end

  describe "strict key enforcement (Law U15)" do
    it "tracks unrecognized keys on from_h and []= and fails validation" do
      bad = contract_class.from_h("title" => "Ok", "rogue_field" => "boom")
      expect(bad).not_to be_valid
      expect(bad.errors[:base]).to include("unrecognized metadata key 'rogue_field'")

      instance = contract_class.new(title: "Clean")
      expect(instance).to be_valid
      instance["unknown_attr"] = 42
      expect(instance).not_to be_valid
      expect(instance.errors[:base]).to include("unrecognized metadata key 'unknown_attr'")
    end
  end

  describe "hash-like helpers and equality" do
    it "supports [], key?, dig, ==, empty?, blank?, present?, to_json, and as_json" do
      meta = contract_class.new(title: "Notes", retries: 4, enabled: true)

      expect(meta[:title]).to eq("Notes")
      expect(meta[:nonexistent]).to be_nil
      expect(meta.key?(:retries)).to be(true)
      expect(meta.key?(:missing)).to be(false)
      expect(meta.dig(:title)).to eq("Notes")
      expect(meta == { "title" => "Notes", "retries" => 4, "enabled" => true }).to be(true)
      expect(meta == contract_class.new(title: "Notes", retries: 4, enabled: true)).to be(true)
      expect(meta.present?).to be(true)
      expect(JSON.parse(meta.to_json)).to include("title" => "Notes")
      expect(meta.as_json).to include("retries" => 4)

      empty_meta = contract_class.new(title: nil, retries: nil, enabled: nil)
      expect(empty_meta.empty?).to be(true)
      expect(empty_meta.blank?).to be(true)
    end
  end

  describe "JobSerializer" do
    it "round-trips ApplicationMetadata instances across ActiveJob serialization" do
      serializer = ApplicationMetadata::JobSerializer.instance
      instance = contract_class.new(title: "Async", retries: 7, enabled: true)

      expect(serializer.serialize?(instance)).to be(true)
      expect(serializer.serialize?({})).to be(false)

      serialized = serializer.serialize(instance)
      restored = serializer.deserialize(serialized)

      expect(restored).to be_a(contract_class)
      expect(restored.title).to eq("Async")
      expect(restored.retries).to eq(7)
      expect(restored.enabled).to be(true)
    end
  end
end
