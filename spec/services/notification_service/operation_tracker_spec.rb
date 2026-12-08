# frozen_string_literal: true

require "rails_helper"

RSpec.describe NotificationService::OperationTracker do
  let(:user) { create(:user) }
  let(:operation_id) { "summarize:#{SecureRandom.uuid}" }

  before do
    allow(SocketService::Client).to receive(:broadcast)
  end

  it "creates and updates UserNotification idempotently and broadcasts socket payload" do
    operation = {
      user_id: user.id,
      operation_id: operation_id,
      operation_type: NotificationConstants::OperationType::ASSET_COMPRESSION,
      title: "Processing",
      message: "Compressing media",
      link: "/admin/assets/123",
      data: { asset_id: "123", unused: nil }
    }

    created = described_class.transition(operation: operation, status: NotificationConstants::OperationStatus::PROCESSING)
    expect(created).to be_persisted
    expect(created.clients).to eq(NotificationConstants::Client::ADMIN_PORTAL)
    expect(SocketService::Client).to have_received(:broadcast).once

    updated = described_class.transition(
      operation: operation,
      status: NotificationConstants::OperationStatus::FAILED,
      error: "Disk full",
      broadcast: false
    )
    expect(updated.id).to eq(created.id)
    expect(updated.message).to eq("Disk full")
    expect(updated.operation_status).to eq(NotificationConstants::OperationStatus::FAILED)
    expect(SocketService::Client).to have_received(:broadcast).once
  end

  it "rescues unexpected errors without raising" do
    allow(UserNotification).to receive(:find_or_initialize_by).and_raise(ActiveRecord::StatementInvalid, "db glitch")

    result = described_class.transition(
      operation: { user_id: user.id, operation_id: "op_err", title: "T", message: "M", operation_type: "summary" },
      status: NotificationConstants::OperationStatus::FAILED
    )
    expect(result).to be_nil
  end
end
