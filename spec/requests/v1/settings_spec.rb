# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1::Settings", type: :request do
  it "serves public app settings without authentication" do
    get "/v1/settings/public"

    expect(response).to have_http_status(:ok)
    data = JSON.parse(response.body)["data"]
    expect(data["free_credits_enabled"]).to be(true)
    expect(data["free_credits_amount"]).to eq(10.0)
    expect(data["feedback_reward_enabled"]).to be(false)
    expect(data["feedback_reward_credits"]).to eq(0.0)
    expect(data).to have_key("ios_store_url")
    expect(data).to have_key("android_store_url")
  end

  it "reflects admin-updated promotion settings" do
    AppSetting.current.update!(free_credits_enabled: false, free_credits_amount: 250)

    get "/v1/settings/public"
    data = JSON.parse(response.body)["data"]

    expect(data["free_credits_enabled"]).to be(false)
    expect(data["free_credits_amount"]).to eq(0)
    expect(data["configured_free_credits_amount"]).to eq(250.0)
  end

  it "zeroes signup grants when the promotion is off" do
    AppSetting.current.update!(free_credits_enabled: false)

    expect(CreditsService.initial_free_credits).to eq(0)
  end

  it "grants AppSetting.free_credits_amount directly using the unified decimal scale" do
    AppSetting.current.update!(free_credits_enabled: true, free_credits_amount: 100)

    expect(CreditsService.initial_free_credits).to eq(100)
  end

  it "reads and updates authenticated user notification preferences on users.preferences" do
    user = create(:user)
    headers = authorization_headers(jwt_for(user))
    allow(CacheService).to receive(:read).and_return(headers["Authorization"].split.last)

    get "/v1/settings/preferences", headers: headers
    expect(response).to have_http_status(:ok)
    data = JSON.parse(response.body)["data"]
    expect(data["alerts_enabled"]).to be(true)
    expect(data["alert_lead_minutes"]).to eq(30)

    put "/v1/settings/preferences",
        params: { alerts_enabled: false, alert_lead_minutes: 15 },
        headers: headers
    expect(response).to have_http_status(:ok)
    user.reload
    expect(user.preferences.alerts_enabled).to be(false)
    expect(user.preferences.alert_lead_minutes).to eq(15)
  end

  it "reads and updates dynamic credits_per_usd via admin settings and applies it to CreditsService" do
    admin = create(:user, :super_admin)
    token = jwt_for(admin)
    headers = authorization_headers(token)
    allow(CacheService).to receive(:read).and_return(token)
    grant_super_admin_role(admin)

    get "/v1/admin/settings", headers: headers
    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body).dig("data", "credits_per_usd")).to eq(30.0)
    expect(JSON.parse(response.body).dig("data", "subscription_credits_rollover")).to be(false)

    put "/v1/admin/settings",
        params: { credits_per_usd: 50, subscription_credits_rollover: true },
        headers: headers
    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body.dig("data", "credits_per_usd")).to eq(50.0)
    expect(body.dig("data", "subscription_credits_rollover")).to be(true)

    expect(CreditsService.credits_from_usd(BigDecimal("0.20"))).to eq(BigDecimal("10.0"))
  end

  it "grants signup credits only after email confirmation or SSO" do
    unconfirmed = create(:user, :unconfirmed)
    expect(unconfirmed.reload.credits).to eq(0)

    unconfirmed.confirm
    expect(unconfirmed.reload.credits).to eq(10.0)
  end
end
