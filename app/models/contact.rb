# frozen_string_literal: true

# app/models/contact.rb
# Workspace-scoped person remembered from calendar invites or manual entry.
# Links automatically to a confirmed AtomicOS user when their email matches.
class Contact < ApplicationRecord
  has_metadata Contact::Metadata

  belongs_to :user
  belongs_to :linked_user, class_name: "User", optional: true
  has_many :atom_contacts, dependent: :destroy
  has_many :atoms, through: :atom_contacts

  before_validation :normalize_fields
  normalizes :email, with: ->(value) { value.to_s.strip.downcase.presence }

  validates :email,
            format: { with: URI::MailTo::EMAIL_REGEXP },
            uniqueness: { scope: :user_id, case_sensitive: false },
            allow_blank: true
  validates :display_name,
            presence: true,
            if: -> { email.blank? }
  validates :display_name, length: { maximum: ContactConstants::MAX_DISPLAY_NAME_LENGTH }, allow_blank: true

  scope :for_user, ->(owner) { where(user: owner) }
  scope :recent, -> { order(Arel.sql("COALESCE(contacts.last_met_at, contacts.created_at) DESC")) }

  def linked?
    linked_user_id.present?
  end

  def resolved_voice_sample
    active_linked_user&.voice_sample.presence || voice_sample.presence
  end

  def has_voice_profile?
    resolved_voice_sample.present?
  end

  def active_linked_user
    return nil unless linked_user&.kept? && linked_user&.confirmed?

    linked_user
  end

  def resolved_display_name
    linked_name = active_linked_user&.name.to_s.strip
    return linked_name if linked_name.present?

    local_name = display_name.to_s.strip
    return local_name if local_name.present?

    email.to_s.split("@").first.to_s.tr("._-", " ").titleize
  end

  def resolved_avatar_url
    active_linked_user&.get_avatar_url
  end

  private

  def normalize_fields
    self.email = email.to_s.strip.downcase.presence
    self.display_name = display_name.to_s.strip.presence
  end
end
