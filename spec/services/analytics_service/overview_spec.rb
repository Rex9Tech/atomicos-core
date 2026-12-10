# frozen_string_literal: true

require "rails_helper"

RSpec.describe AnalyticsService::Overview, type: :service do
  describe "#call" do
    it "returns calculated KPIs, time-series data, and breakdowns for 30d default" do
      user = create(:user)
      initial_granted = CreditTransaction.kept.where(kind: CreditConstants::Kind::GRANT).sum(:amount).to_f
      product = create(:payment_product, unit_amount: 5000)
      create(:payment_purchase, user: user, product: product, unit_amount: 5000, status: PaymentConstants::PurchaseStatus::SUCCEEDED)
      create(:payment_subscription, user: user, product: product, status: PaymentConstants::SubscriptionStatus::ACTIVE, unit_amount: 5000, interval: PaymentConstants::BillingInterval::MONTH)
      room = create(:chat_room, user: user)
      create(:chat_message, room: room, role: AiConstants::ChatRole::USER, content: "Hello AI")
      create(:chat_message, room: room, role: AiConstants::ChatRole::ASSISTANT, content: "Hello human")
      create(:log_client, user: user, platform: "web", severity: "error")
      create(:feedback, user: user, rating: 5)

      category = user.categories.create!(name: "Leadership")
      atom = user.atoms.create!(
        title: "Product Sync",
        source: AtomConstants::Source::MEETING,
        status: AtomConstants::Status::COMPLETED,
        duration_secs: 600,
        share_token: "share-token-1",
        shared_at: Time.current,
        category: category
      )
      recording = Recording.create!(
        user: user,
        atom: atom,
        title: "Product Sync Audio",
        status: RecordingConstants::Status::COMPLETED,
        duration_secs: 600
      )
      Recording::Transcript.create!(
        recording: recording,
        atom: atom,
        sequence_index: 0,
        text: "Welcome to product sync."
      )
      ai_profile = create(:ai_profile)
      Ai::Run.create!(
        user: user,
        profile: ai_profile,
        feature: "summarize",
        provider: "gemini",
        model: "gemini-3.5-flash",
        status: AiConstants::RunStatus::COMPLETED,
        cost: 0.0125
      )
      CreditTransaction.create!(
        user: user,
        kind: CreditConstants::Kind::GRANT,
        amount: 500,
        balance_after: 500
      )
      CreditTransaction.create!(
        user: user,
        kind: CreditConstants::Kind::SPEND,
        amount: -100,
        balance_after: 400
      )

      result = described_class.call(period: "30d")

      expect(result[:period]).to eq(AnalyticsConstants::Period::THIRTY_DAYS)
      expect(result[:grain]).to eq(AnalyticsConstants::Grain::DAILY)
      expect(result[:kpis][:total_users]).to be >= 1
      expect(result[:kpis][:new_users]).to be >= 1
      expect(result[:kpis][:total_revenue]).to eq(100.0) # $50 one-time + $50 recurring
      expect(result[:kpis][:period_revenue]).to eq(100.0) # $50 one-time + $50 recurring
      expect(result[:kpis][:period_purchases]).to eq(1)
      expect(result[:kpis][:active_subscriptions]).to eq(1)
      expect(result[:kpis][:total_messages]).to eq(2)
      expect(result[:kpis][:user_messages]).to eq(1)
      expect(result[:kpis][:ai_messages]).to eq(1)
      expect(result[:kpis][:unresolved_errors]).to eq(1)
      expect(result[:kpis][:period_feedbacks]).to eq(1)

      expect(result[:kpis][:total_atoms]).to eq(1)
      expect(result[:kpis][:period_atoms]).to eq(1)
      expect(result[:kpis][:completed_atoms]).to eq(1)
      expect(result[:kpis][:shared_atoms]).to eq(1)
      expect(result[:kpis][:total_recordings]).to eq(1)
      expect(result[:kpis][:period_recordings]).to eq(1)
      expect(result[:kpis][:total_recording_minutes]).to eq(10.0)
      expect(result[:kpis][:total_transcript_chunks]).to eq(1)
      expect(result[:kpis][:total_categories]).to eq(2) # default "General" + "Leadership"
      expect(result[:kpis][:period_ai_runs]).to eq(1)
      expect(result[:kpis][:period_ai_cost]).to eq(0.0125)
      expect(result[:kpis][:period_credits_spent]).to eq(100.0)
      expect(result[:kpis][:period_credits_granted]).to eq(initial_granted + 500.0)

      expect(result[:time_series]).to be_an(Array)
      expect(result[:time_series].size).to be >= 28
      expect(result[:time_series].last).to include(:atoms, :recordings, :ai_runs, :ai_cost)

      expect(result[:breakdowns][:subscriptions_by_interval]).to eq({ "month" => 1 })
      expect(result[:breakdowns][:feedback_ratings]).to eq({ 5 => 1 })
      expect(result[:breakdowns][:errors_by_platform]).to eq({ "web" => 1 })
      expect(result[:breakdowns][:atoms_by_source]).to eq({ "meeting" => 1 })
      expect(result[:breakdowns][:atoms_by_status]).to eq({ "completed" => 1 })
      expect(result[:breakdowns][:recordings_by_status]).to eq({ "completed" => 1 })
      expect(result[:breakdowns][:ai_runs_by_feature]).to eq({ "summarize" => 1 })
      expect(result[:breakdowns][:credits_by_kind]).to eq({ "grant" => initial_granted + 500.0, "spend" => 100.0 })
    end

    it "supports hourly grain for today and yesterday" do
      today_result = described_class.call(period: AnalyticsConstants::Period::TODAY)
      expect(today_result[:grain]).to eq(AnalyticsConstants::Grain::HOURLY)

      yesterday_result = described_class.call(period: AnalyticsConstants::Period::YESTERDAY)
      expect(yesterday_result[:grain]).to eq(AnalyticsConstants::Grain::HOURLY)
    end
  end
end
