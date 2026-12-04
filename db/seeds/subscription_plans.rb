# frozen_string_literal: true

# db/seeds/subscription_plans.rb
#
# Idempotent seed for AtomicOS subscription plans (Month / Year only).
# Run via: bundle exec rails runner db/seeds/subscription_plans.rb
#
# Conversion: 1 Customer Credit = 100 Actual Credits (1 Credit ≈ 10 Minutes)
#   - Month: $25/mo | 480 Credits (48,000 Actual)  | 4,800 Minutes (80 hrs) per month
#   - Year:  $240/yr | 5,760 Credits (576,000 Actual) | 4,800 Minutes/month, billed yearly ($20/mo)
#
# Admin can edit USD (unit_amount, in cents) and MMK (mmk_amount, in MMK)
# on each package in Core Admin (/admin/payment/products) or Web Admin.
# MMK conversions below follow the PM rate: 1 USD = 5,000 MMK (editable).

SUBSCRIPTION_PLANS = [
  {
    code: "ATMMONTH01",
    name: "Month",
    description: "480 Credits · 4,800 mins (80 hrs) per month",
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
    description: "5,760 Credits (480/mo) · 57,600 mins (960 hrs) per year",
    unit_amount: 24000, # $240.00 USD ($20/mo equivalent)
    mmk_amount: 1_200_000,
    currency: PaymentConstants::Currency::USD,
    interval: PaymentConstants::BillingInterval::YEAR,
    credits: CreditsService.from_customer_credits(5760), # 576,000 Actual Credits (12 x 480/mo)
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
