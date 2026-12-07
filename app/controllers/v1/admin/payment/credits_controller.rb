# frozen_string_literal: true

# app/controllers/v1/admin/payment/credits_controller.rb
#
# Credit-usage reporting for the admin portal: full credit ledger plus
# transparent breakdown of credits, actual USD API cost, tokens, and audio time.
class V1::Admin::Payment::CreditsController < V1::ApplicationController
  # GET /v1/admin/payment/credits
  def index
    filters = filter_params
    transactions = CreditTransaction.includes(:user)
    transactions = transactions.where(kind: filters[:kind]) if filters[:kind].present?
    transactions = transactions.where(source: filters[:source]) if filters[:source].present?
    transactions = transactions.where(user_id: filters[:user_id]) if filters[:user_id].present?
    transactions = search(transactions, search_term: filters[:search])
    pagy, records = pagy(:offset, transactions.order(created_at: :desc), limit: filters[:limit])

    render_json_response(
      status_code: 200,
      message: payment_message(MessageService::Payment::CREDIT_TRANSACTIONS_FETCHED),
      **CreditTransactionSerializer.collection_pagy(records, pagy)
    )
  end

  # GET /v1/admin/payment/credits/summary
  def summary
    precision = CreditConstants::Pricing::PRECISION
    spend_scope = CreditTransaction.where(kind: CreditConstants::Kind::SPEND)
    grant_scope = CreditTransaction.where(kind: CreditConstants::Kind::GRANT)

    spend_by_source = spend_scope.group(:source).sum(:amount).transform_values do |value|
      value.to_d.abs.to_f.round(precision)
    end

    # Purchases are recorded as "purchase:<uuid>" - collapse for readability.
    grant_by_source = Hash.new(0.0)
    grant_scope.group(:source).sum(:amount).each do |source, total|
      key = source.to_s.start_with?(CreditConstants::Source::PURCHASE) ? CreditConstants::Source::PURCHASE : source.presence || "other"
      grant_by_source[key] = (grant_by_source[key] + total.to_d.to_f).round(precision)
    end

    usage_metrics = Ai::Run.where(status: AiConstants::RunStatus::COMPLETED)
    render_json_response(
      status_code: 200,
      message: payment_message(MessageService::Payment::CREDIT_SUMMARY_FETCHED),
      data: {
        totals: {
          granted: grant_scope.sum(:amount).to_f.round(precision),
          spent: spend_scope.sum(:amount).abs.to_f.round(precision),
          outstanding: User.sum(:credits).to_f.round(precision),
          users_with_credits: User.where("credits > 0").count,
          actual_cost_usd: usage_metrics.sum(:cost).to_f.round(AiConstants::Pricing::DECIMAL_PRECISION),
          total_prompt_tokens: usage_metrics.sum(:prompt_tokens).to_i,
          total_completion_tokens: usage_metrics.sum(:completion_tokens).to_i,
          total_audio_seconds: usage_metrics.where(feature: AiConstants::RunFeature::TRANSCRIBE)
                                            .sum("COALESCE((metadata->>'audio_seconds')::numeric, 0)").to_f.round(2)
        },
        spend_by_source: spend_by_source,
        grant_by_source: grant_by_source
      }
    )
  end

  private

  def permission_resource_name
    IamConstants::Resource::PAYMENT_CREDITS
  end

  def filter_params
    params.permit(:kind, :source, :user_id, :search, :limit, :page)
  end

  def search(scope, search_term: nil)
    return scope if search_term.blank?

    term = "%#{ActiveRecord::Base.sanitize_sql_like(search_term.strip)}%"
    scope.left_joins(:user).where(
      "users.email ILIKE :term OR users.username ILIKE :term OR credit_transactions.source ILIKE :term",
      term: term
    )
  end

  def payment_message(key, **options)
    MessageService::Payment.t(key, **options)
  end
end
