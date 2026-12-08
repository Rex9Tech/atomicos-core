# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Constants integrity" do
  it "enforces SettingConstants 30-day session timeout default (2,592,000s)" do
    timeout_entry = SettingConstants::REGISTRY.find { |entry| entry[:key] == SettingConstants::Keys::AUTH_SESSION_TIMEOUT_SECONDS }
    expect(timeout_entry[:default_value].to_i).to eq(2_592_000)
    expect(AppConfig::JWT_EXPIRATION).to eq(30 * 24 * 60 * 60)
  end

  it "keeps IAM, AI, Atom, Auth, Credit, Log, Media, Notification, Payment, Recording, Sort, Speech, and Version constants frozen and populated" do
    expect(IamConstants::Resource::ALL).to include(
      IamConstants::Resource::ATOMS,
      IamConstants::Resource::CHAT_MESSAGES,
      IamConstants::Resource::PAYMENT_CREDITS
    )
    expect(IamConstants::Action::ALL).to eq(%w[read create update delete])

    expect(AiConstants::Provider::ALL).not_to be_empty
    expect(AiConstants::RunFeature::ALL).to include(AiConstants::RunFeature::PREP_BRIEF, AiConstants::RunFeature::FOLLOW_UP_DRAFT)

    expect(AtomConstants::Source::ALL).not_to be_empty
    expect(AtomConstants::Status::ALL).not_to be_empty
    expect(AuthConstants::Platform::ALL).to eq(%w[web android ios])
    expect(CreditConstants::Kind::ALL).to eq(%w[grant spend])
    expect(LogConstants::Severity::ALL).not_to be_empty
    expect(MediaConstants::Status::ALL).not_to be_empty
    expect(NotificationConstants::OperationStatus::ALL).not_to be_empty
    expect(PaymentConstants::Provider::ALL).not_to be_empty
    expect(RecordingConstants::Status::ALL).not_to be_empty
    expect(SeedConstants).to be_a(Module)
    expect(SortConstants::Columns::USER).not_to be_empty
    expect(SpeechConstants::Live::TYPE_FINAL).to eq("final")
    expect(VersionConstants::Status::ALL).not_to be_empty
    expect(AccessConstants::AccessStatus::ALL).to eq(%w[active expired revoked])
  end
end
