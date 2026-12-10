# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1::Admin::Payment::CreditsController", type: :request do
  let(:admin) { create(:user, :admin, credits: 25.0) }
  let(:token) { jwt_for(admin) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_admin_permissions(admin, IamConstants::Resource::PAYMENT_CREDITS, :read)
  end

  describe "authorization" do
    it "returns 401 without token and 403 for non-admin or missing permission" do
      get "/v1/admin/payment/credits"
      expect(response).to have_http_status(:unauthorized)

      member = create(:user)
      member_token = jwt_for(member)
      allow(CacheService).to receive(:read).and_return(member_token)
      get "/v1/admin/payment/credits", headers: authorization_headers(member_token)
      expect(response).to have_http_status(:forbidden)

      other_admin = create(:user, :admin)
      other_token = jwt_for(other_admin)
      allow(CacheService).to receive(:read).and_return(other_token)
      get "/v1/admin/payment/credits/summary", headers: authorization_headers(other_token)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /v1/admin/payment/credits" do
    it "filters credit transactions by kind, source, user_id, and search term" do
      alice = create(:user, email: "alice_credit@example.com", username: "alicecredit", credits: 10)
      bob = create(:user, email: "bob_credit@example.com", username: "bobcredit", credits: 20)

      alice_grant = CreditTransaction.create!(
        user: alice,
        kind: CreditConstants::Kind::GRANT,
        source: "purchase:#{SecureRandom.uuid}",
        amount: 50,
        balance_after: 60
      )
      alice_spend = CreditTransaction.create!(
        user: alice,
        kind: CreditConstants::Kind::SPEND,
        source: CreditConstants::Source::CHAT,
        amount: -2.5,
        balance_after: 57.5
      )
      CreditTransaction.create!(
        user: bob,
        kind: CreditConstants::Kind::SPEND,
        source: CreditConstants::Source::TRANSCRIPTION,
        amount: -4.0,
        balance_after: 16.0
      )

      get "/v1/admin/payment/credits",
          params: { kind: CreditConstants::Kind::GRANT, user_id: alice.id, source: alice_grant.source },
          headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.map { |row| row.dig("attributes", "id") }).to eq([ alice_grant.id ])

      get "/v1/admin/payment/credits",
          params: { user_id: alice.id, source: CreditConstants::Source::CHAT },
          headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.map { |row| row.dig("attributes", "id") }).to eq([ alice_spend.id ])

      get "/v1/admin/payment/credits", params: { search: "bobcredit", kind: CreditConstants::Kind::SPEND }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response_data.size).to eq(1)
      expect(response_data.first.dig("attributes", "source")).to eq(CreditConstants::Source::TRANSCRIPTION)
    end
  end

  describe "GET /v1/admin/payment/credits/summary" do
    it "aggregates credit totals, token usage, audio seconds, and collapsed purchase grants" do
      user_a = create(:user, credits: 100.0)
      profile = create(:ai_profile, key: AiConstants::ProfileKey::CHAT)

      baseline_granted = CreditTransaction.where(kind: CreditConstants::Kind::GRANT).sum(:amount).to_f
      baseline_spent = CreditTransaction.where(kind: CreditConstants::Kind::SPEND).sum(:amount).abs.to_f

      CreditTransaction.create!(
        user: user_a,
        kind: CreditConstants::Kind::GRANT,
        source: "purchase:#{SecureRandom.uuid}",
        amount: 80.0,
        balance_after: 80.0
      )
      CreditTransaction.create!(
        user: user_a,
        kind: CreditConstants::Kind::GRANT,
        source: CreditConstants::Source::BACKFILL,
        amount: 20.0,
        balance_after: 100.0
      )
      CreditTransaction.create!(
        user: user_a,
        kind: CreditConstants::Kind::SPEND,
        source: CreditConstants::Source::CHAT,
        amount: -5.5,
        balance_after: 94.5
      )

      Ai::Run.create!(
        user: user_a,
        profile: profile,
        feature: AiConstants::RunFeature::CHAT,
        provider: AiConstants::Provider::DEEPSEEK,
        model: "deepseek-chat",
        status: AiConstants::RunStatus::COMPLETED,
        prompt_tokens: 120,
        completion_tokens: 80,
        total_tokens: 200,
        cost: 0.0025
      )
      Ai::Run.create!(
        user: user_a,
        profile: nil,
        feature: AiConstants::RunFeature::TRANSCRIBE,
        provider: AiConstants::Provider::GEMINI,
        model: "gemini-3.5-flash",
        status: AiConstants::RunStatus::COMPLETED,
        prompt_tokens: 0,
        completion_tokens: 0,
        total_tokens: 0,
        cost: 0.01,
        metadata: { "audio_seconds" => 45.5 }
      )

      get "/v1/admin/payment/credits/summary", headers: headers

      expect(response).to have_http_status(:ok)
      totals = response_data.fetch("totals")
      expect(totals["granted"]).to eq((baseline_granted + 100.0).round(CreditConstants::Pricing::PRECISION))
      expect(totals["spent"]).to eq((baseline_spent + 5.5).round(CreditConstants::Pricing::PRECISION))
      expect(totals["outstanding"]).to be >= 125.0
      expect(totals["total_prompt_tokens"]).to eq(120)
      expect(totals["total_completion_tokens"]).to eq(80)
      expect(totals["total_audio_seconds"]).to eq(45.5)
      expect(response_data["spend_by_source"]).to include(CreditConstants::Source::CHAT => 5.5)
      expect(response_data["grant_by_source"]).to include(
        CreditConstants::Source::PURCHASE => 80.0,
        CreditConstants::Source::BACKFILL => 20.0
      )
    end
  end
end
