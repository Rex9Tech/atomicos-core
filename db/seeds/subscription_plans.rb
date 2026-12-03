# frozen_string_literal: true

# db/seeds/subscription_plans.rb
#
# Idempotent seed for AtomicOS packages (pay-as-you-go packs + subscriptions).
# Run via: bundle exec rails runner db/seeds/subscription_plans.rb
#
# Conversion: 1 Customer Credit = 100 Actual Credits (1 Credit ≈ 10 Minutes)
#   - 60 mins:   $0.20  | 6 Credits (600 Actual)     | 60 Minutes (1 hr)
#   - 300 mins:  $1.00  | 30 Credits (3,000 Actual)  | 300 Minutes (5 hrs)
#   - 6000 mins: $20.00 | 600 Credits (60,000 Actual) | 6,000 Minutes (100 hrs)
#   - Month:     $25/mo | 480 Credits (48,000 Actual) | 4,800 Minutes (80 hrs)
#   - Year:      $20/yr | 480 Credits (48,000 Actual) | 4,800 Minutes (80 hrs)
#
# Admin can edit USD (unit_amount, in cents) and MMK (mmk_amount, in MMK)
# on each package in Core Admin (/admin/payment/products) or Web Admin.
# MMK conversions below follow the PM rate: 1 USD = 5,000 MMK (editable).

SUBSCRIPTION_PLANS = [
  {
    code: "ATM060MIN1",
    name: "60 mins",
    description: nil,
    unit_amount: 20, # $0.20 USD
    mmk_amount: 1_000,
    currency: PaymentConstants::Currency::USD,
    interval: nil,
    credits: CreditsService.from_customer_credits(6), # 600 Actual Credits
    available_on_myanmyanpay: true,
    active: true
  },
  {
    code: "ATM300MIN1",
    name: "300 mins",
    description: nil,
    unit_amount: 100, # $1.00 USD
    mmk_amount: 5_000,
    currency: PaymentConstants::Currency::USD,
    interval: nil,
    credits: CreditsService.from_customer_credits(30), # 3,000 Actual Credits
    available_on_myanmyanpay: true,
    active: true
  },
  {
    code: "ATM6KMIN01",
    name: "6000 mins",
    description: nil,
    unit_amount: 2000, # $20.00 USD
    mmk_amount: 100_000,
    currency: PaymentConstants::Currency::USD,
    interval: nil,
    credits: CreditsService.from_customer_credits(600), # 60,000 Actual Credits
    available_on_myanmyanpay: true,
    active: true
  },
  {
    code: "ATMMONTH01",
    name: "Month",
    description: "4800 mins (80 hrs)",
    unit_amount: 2500, # $25.00 USD
    mmk_amount: 125_000,
    currency: PaymentConstants::Currency::USD,
    interval: PaymentConstants::BillingInterval::MONTH,
    credits: CreditsService.from_customer_credits(480), # 48,000 Actual Credits
    available_on_myanmyanpay: true,
    active: true
  },
  {
    code: "ATMYEAR001",
    name: "Year",
    description: "4800 mins (80 hrs)",
    unit_amount: 2000, # $20.00 USD
    mmk_amount: 100_000,
    currency: PaymentConstants::Currency::USD,
    interval: PaymentConstants::BillingInterval::YEAR,
    credits: CreditsService.from_customer_credits(480), # 48,000 Actual Credits
    available_on_myanmyanpay: true,
    active: true
  }
].freeze

# Retires the previous lineup (Basic / Pro / Business) on existing installs.
RETIRED_PLAN_CODES = %w[ATMBASIC01 ATMPRO0001 ATMBUSIN01].freeze

SUBSCRIPTION_PLANS.each do |attrs|
  existing = Payment::Product.find_by(code: attrs[:code]) ||
             Payment::Product.find_by(name: attrs[:name])
  if existing
    existing.update!(attrs.except(:code))
    puts "[Seed] Updated plan: #{existing.name} (#{existing.display_price} / #{existing.display_mmk_price}, #{CreditsService.to_customer_credits(existing.credits)} credits)"
  else
    result = Payment::Providers::Client.create_product(attrs)
    if result[:error]
      puts "[Seed] Failed to create #{attrs[:name]}: #{result[:error]}"
    else
      product = result[:data]
      puts "[Seed] Created plan: #{product.name} (#{product.display_price} / #{product.display_mmk_price}, #{CreditsService.to_customer_credits(product.credits)} credits)"
    end
  end
end

Payment::Product.where(code: RETIRED_PLAN_CODES, active: true).each do |product|
  product.update!(active: false)
  puts "[Seed] Retired plan: #{product.name} (#{product.code})"
end
