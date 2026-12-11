# frozen_string_literal: true

# app/models/atom_contact.rb
# Join record linking an Atom meeting/note to a workspace Contact.
class AtomContact < ApplicationRecord
  belongs_to :atom
  belongs_to :contact

  validates :contact_id, uniqueness: { scope: :atom_id }
  validates :source, inclusion: { in: ContactConstants::Source::ALL }
  validates :rsvp_status, inclusion: { in: ContactConstants::RsvpStatus::ALL }, allow_nil: true
end
