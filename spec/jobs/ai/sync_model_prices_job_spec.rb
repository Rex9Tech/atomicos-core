# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::SyncModelPricesJob, type: :job do
  it "enqueues on the ai queue and invokes Ai::PriceSyncService.sync!" do
    allow(Ai::PriceSyncService).to receive(:sync!)

    expect { described_class.perform_later }.to have_enqueued_job(described_class).on_queue("ai")

    described_class.perform_now
    expect(Ai::PriceSyncService).to have_received(:sync!)
  end
end
