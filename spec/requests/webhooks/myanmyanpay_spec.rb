# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MyanMyanPay webhooks", type: :request do
  let(:payload) do
    {
      transactionRefId: "mmpay_evt_1",
      orderId: "ord_123",
      status: "SUCCESS"
    }.to_json
  end

  let(:mmpay_event) do
    Payment::Providers::Myanmyanpay::WebhookEvent.new(
      id: "mmpay_evt_1",
      type: "tx:success",
      livemode: false,
      payload: { "transactionRefId" => "mmpay_evt_1", "orderId" => "ord_123", "status" => "SUCCESS" }
    )
  end

  let(:webhook_headers) do
    {
      AuthConstants::Headers::MMPAY_NONCE => "nonce_123",
      AuthConstants::Headers::MMPAY_SIGNATURE => "sig_abc",
      "CONTENT_TYPE" => "application/json"
    }
  end

  before do
    allow(Payment::Providers::Client).to receive(:verify_webhook).and_return(mmpay_event)
    allow(Payment::Providers::Client).to receive(:supported_webhook_event?).and_return(true)
  end

  it "verifies, persists, and queues a supported webhook event" do
    expect do
      post "/webhooks/myanmyanpay", params: payload, headers: webhook_headers
    end.to change(Payment::WebhookEvent, :count).by(1).and have_enqueued_job(Payment::ProcessWebhookJob)

    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body).to include(
      "received" => true,
      "event_id" => "mmpay_evt_1",
      "status" => NotificationConstants::OperationStatus::QUEUED,
      "operation_type" => NotificationConstants::OperationType::PAYMENT_WEBHOOK
    )
    expect(Payment::Providers::Client).to have_received(:verify_webhook).with(
      payload,
      { nonce: "nonce_123", signature: "sig_abc" },
      provider: PaymentConstants::Provider::MYANMYANPAY
    )
  end

  it "acknowledges unsupported event types without persistence or queueing" do
    allow(Payment::Providers::Client).to receive(:supported_webhook_event?).and_return(false)

    post "/webhooks/myanmyanpay", params: payload, headers: webhook_headers

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body)).to include("received" => true, "status" => "ignored", "order_id" => "ord_123")
    expect(Payment::WebhookEvent.count).to eq(0)
    expect(Payment::ProcessWebhookJob).not_to have_been_enqueued
  end

  it "does not requeue an already-processed webhook event" do
    create(
      :payment_webhook_event,
      provider: PaymentConstants::Provider::MYANMYANPAY,
      provider_event_id: "mmpay_evt_1",
      status: "processed",
      processed_at: Time.current
    )

    post "/webhooks/myanmyanpay", params: payload, headers: webhook_headers

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body)).to include("received" => true, "status" => "already_processed")
    expect(Payment::ProcessWebhookJob).not_to have_been_enqueued
  end

  it "recovers cleanly from RecordNotUnique race conditions on concurrent callbacks" do
    existing = create(
      :payment_webhook_event,
      provider: PaymentConstants::Provider::MYANMYANPAY,
      provider_event_id: "mmpay_evt_1",
      status: "pending"
    )
    allow(Payment::WebhookEvent).to receive(:find_or_create_by!).and_raise(ActiveRecord::RecordNotUnique, "duplicate")
    allow(Payment::WebhookEvent).to receive(:find_by!).and_return(existing)

    post "/webhooks/myanmyanpay", params: payload, headers: webhook_headers

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body)["event_id"]).to eq("mmpay_evt_1")
  end

  it "returns 400 on invalid signature" do
    allow(Payment::Providers::Client).to receive(:verify_webhook)
      .and_raise(Payment::Providers::Myanmyanpay::SignatureVerificationError, "HMAC mismatch")

    post "/webhooks/myanmyanpay", params: payload, headers: webhook_headers

    expect(response).to have_http_status(:bad_request)
    expect(JSON.parse(response.body)).to eq("received" => false, "error" => "invalid signature")
  end

  it "returns 400 on malformed JSON payload" do
    allow(Payment::Providers::Client).to receive(:verify_webhook).and_raise(JSON::ParserError, "unexpected token")

    post "/webhooks/myanmyanpay", params: "{bad", headers: webhook_headers

    expect(response).to have_http_status(:bad_request)
    expect(JSON.parse(response.body)).to eq("received" => false, "error" => "invalid payload")
  end

  it "returns 503 when job queueing fails" do
    allow(Payment::ProcessWebhookJob).to receive(:perform_later)
      .and_raise(SolidQueue::Job::EnqueueError, "queue unavailable")

    post "/webhooks/myanmyanpay", params: payload, headers: webhook_headers

    expect(response).to have_http_status(:service_unavailable)
    expect(JSON.parse(response.body)).to eq("received" => false, "error" => "queue unavailable")
  end

  it "returns 500 when database persistence fails" do
    allow(Payment::WebhookEvent).to receive(:find_or_create_by!)
      .and_raise(ActiveRecord::StatementInvalid, "db connection lost")

    post "/webhooks/myanmyanpay", params: payload, headers: webhook_headers

    expect(response).to have_http_status(:internal_server_error)
    expect(JSON.parse(response.body)).to eq("received" => false, "error" => "persist failed")
  end
end
