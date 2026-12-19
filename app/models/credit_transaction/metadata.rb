# frozen_string_literal: true

# app/models/credit_transaction/metadata.rb
# Deterministic ledger metadata for credit grants and AI consumption spends.
class CreditTransaction
  class Metadata < ApplicationMetadata
    attribute :atom_id, :string
    attribute :ai_run_id, :string
    attribute :room_id, :string
    attribute :order_id, :string
    attribute :product_id, :string
    attribute :product_name, :string
    attribute :feedback_id, :string
    attribute :provider, :string
    attribute :model, :string
    attribute :feature, :string
    attribute :flow, :string
    attribute :prompt_tokens, :integer
    attribute :completion_tokens, :integer
    attribute :cached_tokens, :integer
    attribute :characters, :integer
    attribute :audio_seconds, :float
    attribute :cost_usd, :decimal
    attribute :requested_credits, :decimal
    attribute :capped_to_balance, :boolean
    attribute :note, :string
  end
end
