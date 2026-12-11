# frozen_string_literal: true

# app/models/recording/metadata.rb
# Deterministic metadata contract for Recording sessions (Law U15).
class Recording
  class Metadata < ApplicationMetadata
    attribute :client_platform, :string
    attribute :contacts, default: -> { [] }
  end
end
