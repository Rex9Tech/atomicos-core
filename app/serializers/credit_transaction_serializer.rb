# frozen_string_literal: true

# app/serializers/credit_transaction_serializer.rb
class CreditTransactionSerializer < ApplicationSerializer
  attributes :id, :user_id, :kind, :source, :metadata,
             :created_at, :updated_at

  belongs_to :user, serializer: UserSerializer

  attribute :amount do |transaction|
    transaction.amount.to_f.round(CreditConstants::Pricing::PRECISION)
  end

  attribute :balance_after do |transaction|
    transaction.balance_after.to_f.round(CreditConstants::Pricing::PRECISION)
  end

  attribute :email do |transaction|
    transaction.user&.email
  end

  attribute :username do |transaction|
    transaction.user&.username
  end
end
