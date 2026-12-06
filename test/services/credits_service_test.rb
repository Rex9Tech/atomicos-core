# frozen_string_literal: true

# test/services/credits_service_test.rb
require "test_helper"

class CreditsServiceTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
  end

  test "grant! adds credits and records a ledger entry" do
    balance = CreditsService.grant!(user: @user, amount: 100, source: "signup")

    assert_equal 100, balance
    assert_equal 100, @user.reload.credits

    tx = @user.credit_transactions.order(:created_at).last
    assert_equal 100, tx.amount
    assert_equal 100, tx.balance_after
    assert_equal "grant", tx.kind
    assert_equal "signup", tx.source
  end

  test "spend! deducts credits and records a negative ledger entry" do
    CreditsService.grant!(user: @user, amount: 50, source: "signup")
    balance = CreditsService.spend!(user: @user, amount: 3, source: "chat")

    assert_equal 47, balance
    assert_equal 47, @user.reload.credits

    tx = @user.credit_transactions.order(:created_at).last
    assert_equal(-3, tx.amount)
    assert_equal 47, tx.balance_after
    assert_equal "spend", tx.kind
  end

  test "spend! raises and writes nothing when the balance cannot cover it" do
    CreditsService.grant!(user: @user, amount: 2, source: "signup")

    assert_raises(CreditsService::InsufficientCredits) do
      CreditsService.spend!(user: @user, amount: 3, source: "chat")
    end

    assert_equal 2, @user.reload.credits
    assert_equal 0, @user.credit_transactions.where(kind: "spend").count
  end

  test "initial free allowance comes from AppSetting and is positive" do
    assert_operator CreditsService.initial_free_credits, :>, 0
  end

  test "charge_summary charges CreditConstants default cost when no cost_usd or tokens are supplied" do
    cost = CreditConstants::Pricing::DEFAULT_SUMMARY_CREDITS
    assert_operator cost, :>, 0

    CreditsService.grant!(user: @user, amount: 10, source: CreditConstants::Source::SIGNUP)

    charged = CreditsService.charge_summary(
      user: @user,
      metadata: { "atom_id" => "abc123", "flow" => "asset_upload" }
    )

    assert charged
    assert_equal 10 - cost, @user.reload.credits

    tx = @user.credit_transactions.order(:created_at).last
    assert_equal CreditConstants::Kind::SPEND, tx.kind
    assert_equal CreditConstants::Source::MEETING_SUMMARY, tx.source
    assert_equal(-cost, tx.amount)
    assert_equal "abc123", tx.metadata["atom_id"]
  end

  test "charge_summary returns false and writes nothing when broke" do
    charged = CreditsService.charge_summary(user: @user, metadata: {})

    assert_not charged
    assert_equal 0, @user.reload.credits
    assert_equal 0, @user.credit_transactions.where(kind: CreditConstants::Kind::SPEND).count
  end

  test "apply_subscription_allowance! resets unused credits by default and stays idempotent per source" do
    product = Payment::Product.create!(
      name: "Month Plan",
      unit_amount: 2500,
      currency: "usd",
      interval: "month",
      credits: 480,
      stripe_price_id: "price_test_month_reset",
      active: true
    )

    CreditsService.grant!(user: @user, amount: 50, source: CreditConstants::Source::SIGNUP)

    balance = CreditsService.apply_subscription_allowance!(
      user: @user,
      product: product,
      source: "subscription:sub_1:1000"
    )

    assert_equal BigDecimal("480"), balance
    assert_equal BigDecimal("480"), @user.reload.credits
    reset_tx = @user.credit_transactions.find_by(source: CreditConstants::Source::SUBSCRIPTION_RESET)
    assert_not_nil reset_tx
    assert_equal BigDecimal("-50"), reset_tx.amount
    assert_equal BigDecimal("0"), reset_tx.balance_after

    # Re-running with the exact same period source is an idempotent no-op.
    CreditsService.spend!(user: @user, amount: 10, source: CreditConstants::Source::CHAT)
    repeated = CreditsService.apply_subscription_allowance!(
      user: @user,
      product: product,
      source: "subscription:sub_1:1000"
    )
    assert_equal BigDecimal("470"), repeated
    assert_equal BigDecimal("470"), @user.reload.credits
  end

  test "apply_subscription_allowance! rolls over unused credits when subscription_credits_rollover is enabled" do
    product = Payment::Product.create!(
      name: "Month Plan Rollover",
      unit_amount: 2500,
      currency: "usd",
      interval: "month",
      credits: 480,
      stripe_price_id: "price_test_month_rollover",
      active: true
    )
    AppSetting.current.update!(subscription_credits_rollover: true)

    CreditsService.grant!(user: @user, amount: 50, source: CreditConstants::Source::SIGNUP)

    balance = CreditsService.apply_subscription_allowance!(
      user: @user,
      product: product,
      source: "subscription:sub_2:2000"
    )

    assert_equal BigDecimal("530"), balance
    assert_equal BigDecimal("530"), @user.reload.credits
    assert_nil @user.credit_transactions.find_by(source: CreditConstants::Source::SUBSCRIPTION_RESET)
  end
end
