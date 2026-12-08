# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Core Domain & Admin Serializers" do
  let(:user) { create(:user, name: "Rex User", email: "rex_ser@example.com") }

  it "serializes RecordingSerializer" do
    rec = user.recordings.create!(title: "Town Hall", status: RecordingConstants::Status::COMPLETED, duration_secs: 600)
    attrs = RecordingSerializer.record_attributes(rec).deep_stringify_keys
    expect(attrs).to include("id" => rec.id, "title" => "Town Hall", "duration_secs" => 600)
  end

  it "serializes SettingSerializer" do
    setting = create(:setting, key: "general.app_name", category: "general", value_type: "string", default_value: "AtomicOS", value: "AtomicOS Pro")
    attrs = SettingSerializer.record_attributes(setting).deep_stringify_keys
    expect(attrs).to include("key" => "general.app_name", "typed_value" => "AtomicOS Pro", "customized" => true)
  end

  it "serializes CreditTransactionSerializer" do
    tx = CreditTransaction.create!(user: user, amount: 12.5, balance_after: 22.5, kind: CreditConstants::Kind::GRANT, source: CreditConstants::Source::BACKFILL)
    attrs = CreditTransactionSerializer.record_attributes(tx).deep_stringify_keys
    expect(attrs).to include("kind" => "grant", "amount" => 12.5, "balance_after" => 22.5, "email" => user.email, "username" => user.username)
  end

  it "serializes Ai::ProfileSerializer and Ai::RunSerializer" do
    profile = create(:ai_profile, key: AiConstants::ProfileKey::CHAT)
    profile_attrs = Ai::ProfileSerializer.record_attributes(profile).deep_stringify_keys
    expect(profile_attrs).to include("key" => AiConstants::ProfileKey::CHAT, "provider" => profile.provider, "temperature" => profile.temperature.to_f)

    run = Ai::Run.create!(
      user: user,
      profile: profile,
      feature: AiConstants::RunFeature::CHAT,
      provider: profile.provider,
      model: profile.model,
      status: AiConstants::RunStatus::COMPLETED,
      prompt_tokens: 100,
      completion_tokens: 50,
      cost: 0.0012,
      metadata: { "cached_tokens" => 25 }
    )
    run_attrs = Ai::RunSerializer.record_attributes(run).deep_stringify_keys
    expect(run_attrs).to include("cost" => 0.0012, "cached_tokens" => 25, "profile_key" => AiConstants::ProfileKey::CHAT)
  end

  it "serializes Chat::RoomSerializer" do
    room = create(:chat_room, user: user, title: "Design Room")
    create(:chat_message, room: room, role: AiConstants::ChatRole::USER, content: "Need feedback")
    attrs = Chat::RoomSerializer.record_attributes(room).deep_stringify_keys
    expect(attrs).to include("title" => "Design Room", "user_id" => user.id, "message_count" => 1, "last_message" => "Need feedback", "processing" => false)
  end

  it "serializes Client logs, versions, and user versions serializers (client & admin)" do
    version = Client::Version.create!(
      number: "2.4.0",
      title: "v2.4",
      status: VersionConstants::Status::PUBLISHED,
      ios_build_number: 24,
      android_build_number: 25,
      metadata: { "release_notes" => "Fast load" }
    )
    user_version = Client::UserVersion.create!(
      user: user,
      version: version,
      platform: AuthConstants::Platform::IOS,
      number: "2.4.0",
      build_number: 24,
      last_seen_at: Time.current
    )
    log = Client::Log.create!(
      user: user,
      version: version,
      message: "Timeout on fetch",
      severity: LogConstants::Severity::WARNING,
      platform: LogConstants::Platform::IOS,
      environment: LogConstants::Environment::PRODUCTION
    )

    log_attrs = Client::LogSerializer.record_attributes(log).deep_stringify_keys
    expect(log_attrs).to include("app_version" => "2.4.0", "resolved" => false, "authenticated" => true)

    ver_attrs = Client::VersionSerializer.record_attributes(
      version,
      params: { update_required: true, must_update: false, skip_premium: false, store_url: "https://apps.apple.com" }
    ).deep_stringify_keys
    expect(ver_attrs).to include("number" => "2.4.0", "update_required" => true, "store_url" => "https://apps.apple.com")

    admin_ver_attrs = Client::VersionAdminSerializer.record_attributes(version).deep_stringify_keys
    expect(admin_ver_attrs).to include("number" => "2.4.0", "install_count" => 1)

    uv_attrs = Client::UserVersionSerializer.record_attributes(user_version).deep_stringify_keys
    expect(uv_attrs).to include("platform" => "ios", "number" => "2.4.0", "build_number" => 24)

    admin_uv_attrs = Client::UserVersionAdminSerializer.record_attributes(user_version).deep_stringify_keys
    expect(admin_uv_attrs).to include("user_id" => user.id, "user_email" => user.email, "number" => "2.4.0")
  end

  it "serializes FeedbackSerializer and PublicFeedbackSerializer (omitting private fields)" do
    feedback = Feedback.create!(
      user: user,
      content: "Love the recap view!",
      rating: 5,
      status: FeedbackConstants::Status::REVIEWED,
      category: FeedbackConstants::Category::GENERAL,
      priority: FeedbackConstants::Priority::LOW,
      platform: AuthConstants::Platform::WEB,
      admin_notes: "Feature on landing page"
    )

    full = FeedbackSerializer.record_attributes(feedback).deep_stringify_keys
    expect(full).to include("content" => "Love the recap view!", "admin_notes" => "Feature on landing page", "user_email" => user.email)

    public_attrs = PublicFeedbackSerializer.record_attributes(feedback).deep_stringify_keys
    expect(public_attrs).to include("content" => "Love the recap view!", "user_name" => "Rex User")
    %w[user_email admin_notes metadata platform os device browser].each do |private_key|
      expect(public_attrs).not_to have_key(private_key)
    end
  end

  it "serializes IAM PermissionSerializer, RoleSerializer, and UserRoleSerializer" do
    role = Iam::Role.create!(name: "editor_spec")
    perm = Iam::Permission.create!(action: "read", resource: IamConstants::Resource::ATOMS)
    Iam::RolePermission.create!(role: role, permission: perm)
    user_role = Iam::UserRole.create!(user: user, role: role)

    expect(Iam::PermissionSerializer.record_attributes(perm).deep_stringify_keys).to include("action" => "read", "resource" => "atoms")
    role_attrs = Iam::RoleSerializer.record_attributes(role).deep_stringify_keys
    expect(role_attrs).to include("name" => "editor_spec", "admin" => false, "user_count" => 1)
    expect(role_attrs["permissions"]).to eq("atoms" => [ "read" ])
    expect(Iam::UserRoleSerializer.record_attributes(user_role).deep_stringify_keys).to include("id" => user_role.id)
  end

  it "serializes NotificationSerializer, UserNotificationSerializer, and UserNotificationAdminSerializer" do
    template = create(:notification, event: "summary_ready", in_app_title: "Ready")
    entry = UserNotification.create!(
      user: user,
      notification: template,
      title: "Ready",
      message: "Your note is ready",
      operation_id: "op_1",
      operation_type: NotificationConstants::OperationType::ASSET_COMPRESSION,
      operation_status: NotificationConstants::OperationStatus::COMPLETED
    )

    expect(NotificationSerializer.record_attributes(template).deep_stringify_keys).to include("event" => "summary_ready")
    expect(UserNotificationSerializer.record_attributes(entry).deep_stringify_keys).to include("read" => false, "notification_id" => template.id)
    expect(UserNotificationAdminSerializer.record_attributes(entry).deep_stringify_keys).to include(
      "user_email" => user.email,
      "notification_event" => "summary_ready"
    )
  end

  it "serializes Payment::CouponSerializer, ProductSerializer, PurchaseSerializer, and SubscriptionSerializer" do
    product = create(:payment_product, credits: 480)
    coupon = create(:payment_coupon, referrer: user)
    purchase = create(:payment_purchase, user: user, product: product)
    subscription = create(:payment_subscription, user: user, product: product)

    expect(Payment::CouponSerializer.record_attributes(coupon).deep_stringify_keys).to include(
      "code" => coupon.code,
      "percentage" => true,
      "referrer_username" => user.username
    )
    expect(Payment::ProductSerializer.record_attributes(product).deep_stringify_keys).to include("name" => product.name, "credits" => 480)
    expect(Payment::PurchaseSerializer.record_attributes(purchase).deep_stringify_keys).to include(
      "product_name" => product.name,
      "user_email" => user.email
    )
    expect(Payment::SubscriptionSerializer.record_attributes(subscription).deep_stringify_keys).to include(
      "active" => true,
      "product_name" => product.name,
      "user_email" => user.email
    )
  end
end
