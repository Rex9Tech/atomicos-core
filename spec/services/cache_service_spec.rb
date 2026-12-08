# frozen_string_literal: true

require "rails_helper"

RSpec.describe CacheService do
  let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

  before do
    allow(Rails).to receive(:cache).and_return(memory_store)
  end

  it "namespaces keys with app: and supports write, read, exist?, delete, increment, decrement, and fetch" do
    described_class.write("greeting", "hello", expires_in: 5.minutes)
    expect(memory_store.read("app:greeting")).to eq("hello")
    expect(described_class.read("greeting")).to eq("hello")
    expect(described_class.exist?("greeting")).to be(true)

    expect(described_class.fetch("computed") { 42 }).to eq(42)
    expect(described_class.fetch("computed") { 99 }).to eq(42)

    memory_store.write("app:num", 10, raw: true)
    expect(described_class.increment("num", 2)).to eq(12)
    expect(described_class.decrement("num", 5)).to eq(7)

    described_class.delete("greeting")
    expect(described_class.exist?("greeting")).to be(false)
  end

  it "rescues cache store errors without raising" do
    failing_cache = instance_double(ActiveSupport::Cache::Store)
    allow(failing_cache).to receive(:write).and_raise(StandardError, "cache down")
    allow(failing_cache).to receive(:read).and_raise(StandardError, "cache down")
    allow(failing_cache).to receive(:delete).and_raise(StandardError, "cache down")
    allow(failing_cache).to receive(:increment).and_raise(StandardError, "cache down")
    allow(failing_cache).to receive(:decrement).and_raise(StandardError, "cache down")
    allow(failing_cache).to receive(:exist?).and_raise(StandardError, "cache down")
    allow(failing_cache).to receive(:fetch).and_raise(StandardError, "cache down")
    allow(Rails).to receive(:cache).and_return(failing_cache)

    expect(described_class.write("k", "v")).to be_nil
    expect(described_class.read("k")).to be_nil
    expect(described_class.delete("k")).to be_nil
    expect(described_class.increment("k")).to be_nil
    expect(described_class.decrement("k")).to be_nil
    expect(described_class.exist?("k")).to be(false)
    expect(described_class.fetch("k") { "fallback" }).to eq("fallback")
    expect(described_class.keys("*")).to eq([])
  end
end
