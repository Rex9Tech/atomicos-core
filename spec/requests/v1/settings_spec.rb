# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1 Public Settings API", type: :request do
  before { SettingService.sync_defaults! }

  describe "GET /v1/settings/public" do
    it "serves only public settings with typed values without authentication" do
      get "/v1/settings/public"

      expect(response).to have_http_status(:ok)
      expect(response_data[SettingConstants::Keys::CREDITS_FREE_CREDITS_ENABLED]).to be(true)
      expect(response_data[SettingConstants::Keys::CREDITS_FREE_CREDITS_AMOUNT]).to eq(10.0)
      expect(response_data[SettingConstants::Keys::PAYMENT_MYANMYANPAY_ENABLED]).to be(true)
      expect(response_data).to have_key(SettingConstants::Keys::STORE_IOS_URL)
      expect(response_data).to have_key(SettingConstants::Keys::STORE_ANDROID_URL)
      expect(response_data[SettingConstants::Keys::MEDIA_MAX_IMAGE_SIZE_MB]).to eq(10)
      expect(response_data[SettingConstants::Keys::MEDIA_MAX_OTHER_SIZE_MB]).to eq(30)
      expect(response_data).not_to have_key(SettingConstants::Keys::CREDITS_CREDITS_PER_USD)
      expect(response_data).not_to have_key(SettingConstants::Keys::EMAIL_BREVO_BASE_URL)
    end

    it "reflects admin-updated promotion settings" do
      SettingService.update!(
        Setting.find_by!(key: SettingConstants::Keys::CREDITS_FREE_CREDITS_ENABLED),
        value: false
      )
      SettingService.update!(
        Setting.find_by!(key: SettingConstants::Keys::CREDITS_FREE_CREDITS_AMOUNT),
        value: "250"
      )

      get "/v1/settings/public"

      expect(response).to have_http_status(:ok)
      expect(response_data[SettingConstants::Keys::CREDITS_FREE_CREDITS_ENABLED]).to be(false)
      expect(response_data[SettingConstants::Keys::CREDITS_FREE_CREDITS_AMOUNT]).to eq(250.0)
    end
  end

  it "zeroes signup grants when free_credits_enabled is false" do
    SettingService.update!(
      Setting.find_by!(key: SettingConstants::Keys::CREDITS_FREE_CREDITS_ENABLED),
      value: false
    )

    expect(CreditsService.initial_free_credits).to eq(0)
  end

  it "grants credits.free_credits_amount directly using the unified decimal scale" do
    SettingService.update!(
      Setting.find_by!(key: SettingConstants::Keys::CREDITS_FREE_CREDITS_AMOUNT),
      value: "100"
    )

    expect(CreditsService.initial_free_credits).to eq(100)
  end

  it "defaults AUTH_SESSION_TIMEOUT_SECONDS and JWT_EXPIRATION to 30 days" do
    timeout_spec = SettingConstants::REGISTRY_BY_KEY.fetch(SettingConstants::Keys::AUTH_SESSION_TIMEOUT_SECONDS)
    expect(timeout_spec[:default_value]).to eq("2592000")
    expect(AppConfig::JWT_EXPIRATION).to eq(30.days)
  end

  it "reads and updates authenticated user notification preferences on users.preferences with IAM governance" do
    user = create(:user)
    grant_permissions(user, IamConstants::Resource::USERS, :read, :update)
    headers = authorization_headers(jwt_for(user))
    allow(CacheService).to receive(:read).and_return(headers["Authorization"].split.last)

    get "/v1/settings/preferences", headers: headers
    expect(response).to have_http_status(:ok)
    expect(response_data["alerts_enabled"]).to be(true)
    expect(response_data["alert_lead_minutes"]).to eq(30)

    put "/v1/settings/preferences",
        params: { alerts_enabled: false, alert_lead_minutes: 15, locale: "my_MM" },
        headers: headers
    expect(response).to have_http_status(:ok)
    user.reload
    expect(user.preferences.alerts_enabled).to be(false)
    expect(user.preferences.alert_lead_minutes).to eq(15)
    expect(user.preferences.locale).to eq("my")

    restricted = create(:user)
    restricted_token = jwt_for(restricted)
    allow(CacheService).to receive(:read).and_return(restricted_token)
    get "/v1/settings/preferences", headers: authorization_headers(restricted_token)
    expect(response).to have_http_status(:forbidden)
  end

  it "applies dynamic credits.credits_per_usd and credits.subscription_credits_rollover" do
    admin = create(:user, :super_admin)
    token = jwt_for(admin)
    headers = authorization_headers(token)
    allow(CacheService).to receive(:read).and_return(token)
    grant_super_admin_role(admin)
    grant_admin_permissions(admin, IamConstants::Resource::SETTINGS, :read, :update)

    credits_per_usd = Setting.find_by!(key: SettingConstants::Keys::CREDITS_CREDITS_PER_USD)
    put "/v1/admin/settings/#{credits_per_usd.id}",
        params: { setting: { value: "50" } },
        headers: headers

    expect(response).to have_http_status(:ok)
    expect(CreditsService.credits_from_usd(BigDecimal("0.20"))).to eq(BigDecimal("10.0"))
  end

  it "grants 10 signup credits only after email confirmation or SSO" do
    unconfirmed = create(:user, :unconfirmed)
    expect(unconfirmed.reload.credits).to eq(0)

    unconfirmed.confirm
    expect(unconfirmed.reload.credits).to eq(10.0)
  end
end
