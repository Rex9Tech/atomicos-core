# frozen_string_literal: true

# app/models/contact/metadata.rb
# Deterministic metadata contract for Contact records (Law U15).
class Contact
  class Metadata < ApplicationMetadata
    attribute :notes, :string
    attribute :organization, :string
  end
end
