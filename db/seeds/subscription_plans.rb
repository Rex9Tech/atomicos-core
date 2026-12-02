# frozen_string_literal: true

# db/seeds/subscription_plans.rb
#
# Idempotent seed for AtomicOS monthly subscription packages.
# Run via: bundle exec rails runner db/seeds/subscription_plans.rb
#
# Conversion: 1 Customer Credit = 100 Actual Credits (1 Credit ≈ 10 Minutes)
#   - Basic:    $15/mo | 150 Credits (15,000 Actual)  | ~1,500 Minutes (~25 Hours)
#   - Pro:      $30/mo | 400 Credits (40,000 Actual)  | ~4,000 Minutes (~66.7 Hours)
#   - Business: $60/mo | 1,000 Credits (100,000 Actual) | ~10,000 Minutes (~166.7 Hours)
#
# Admin can edit USD (unit_amount, in cents) and MMK (mmk_amount, in MMK)
# on each package in Core Admin (/admin/payment/products) or Web Admin.

SUBSCRIPTION_PLANS = [
  {
    code: "ATMBASIC01",
    name: "Basic",
    description: "150 Credits/month (~1,500 minutes / ~25 hours of meetings). Pay only for the transcription, AI summaries, and AI chat you use.",
    unit_amount: 1500, # $15.00 USD (Stripe)
    mmk_amount: 65_000, # Editable in Core Admin (MMQR)
    currency: PaymentConstants::Currency::USD,
    interval: PaymentConstants::BillingInterval::MONTH,
    credits: CreditsService.from_customer_credits(150), # 15,000 Actual Credits
    available_on_myanmyanpay: true,
    active: true
  },
  {
    code: "ATMPRO0001",
    name: "Pro",
    description: "400 Credits/month (~4,000 minutes / ~66.7 hours of meetings). Ideal for daily meetings, summaries, and cross-meeting AI chat.",
    unit_amount: 3000, # $30.00 USD (Stripe)
    mmk_amount: 130_000, # Editable in Core Admin (MMQR)
    currency: PaymentConstants::Currency::USD,
    interval: PaymentConstants::BillingInterval::MONTH,
    credits: CreditsService.from_customer_credits(400), # 40,000 Actual Credits
    available_on_myanmyanpay: true,
    active: true
  },
  {
    code: "ATMBUSIN01",
    name: "Business",
    description: "1,000 Credits/month (~10,000 minutes / ~166.7 hours of meetings). Built for heavy meeting schedules and power users.",
    unit_amount: 6000, # $60.00 USD (Stripe)
    mmk_amount: 260_000, # Editable in Core Admin (MMQR)
    currency: PaymentConstants::Currency::USD,
    interval: PaymentConstants::BillingInterval::MONTH,
    credits: CreditsService.from_customer_credits(1000), # 100,000 Actual Credits
    available_on_myanmyanpay: true,
    active: true
  }
].freeze

SUBSCRIPTION_PLANS.each do |attrs|
  existing = Payment::Product.find_by(code: attrs[:code])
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
