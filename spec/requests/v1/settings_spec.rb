require "rails_helper"

RSpec.describe "V1::Settings#public_settings", type: :request do
  it "serves public app settings without authentication" do
    get "/v1/settings/public"

    expect(response).to have_http_status(:ok)
    data = JSON.parse(response.body)["data"]
    expect(data["free_credits_enabled"]).to be(true)
    expect(data["free_credits_amount"]).to eq(100)
    expect(data).to have_key("ios_store_url")
    expect(data).to have_key("android_store_url")
  end

  it "reflects admin-updated promotion settings" do
    AppSetting.current.update!(free_credits_enabled: false, free_credits_amount: 250)

    get "/v1/settings/public"
    data = JSON.parse(response.body)["data"]

    expect(data["free_credits_enabled"]).to be(false)
    expect(data["free_credits_amount"]).to eq(0)
    expect(data["configured_free_credits_amount"]).to eq(250)
  end

  it "zeroes signup grants when the promotion is off" do
    AppSetting.current.update!(free_credits_enabled: false)

    expect(CreditsService.initial_free_credits).to eq(0)
  end

  it "converts the customer-facing free amount to actual credits for signup grants" do
    AppSetting.current.update!(free_credits_enabled: true, free_credits_amount: 100)

    expect(CreditsService.initial_free_credits).to eq(10_000)
  end
end
