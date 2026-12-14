# app/models/category.rb

class Category < ApplicationRecord
  GENERAL_SLUG = "general".freeze

  belongs_to :user, optional: true # optional: admin-panel rows may be unscoped
  has_many :atoms, dependent: :nullify
  has_many :rooms, class_name: "Chat::Room", dependent: :nullify

  validates :name, presence: true
  validates :slug, presence: true

  before_validation :ensure_slug
  after_discard :detach_associations

  scope :ordered, -> { order(:position, :name) }
  scope :for_user, ->(user) { where(user: user) }

  def general?
    slug.to_s.downcase == GENERAL_SLUG
  end

  private

  def detach_associations
    Atom.with_discarded.where(category_id: id).update_all(category_id: nil)
    Chat::Room.with_discarded.where(category_id: id).update_all(category_id: nil)
  end

  # Derives the slug from the name and keeps it unique WITHIN the owner's
  # list (discarded rows included, so a re-created name doesn't trip the
  # composite unique index).
  def ensure_slug
    base = slug.presence || name.to_s.parameterize

    # Non-latin names (e.g. Burmese) parameterize to an empty string, which
    # used to fail the `slug presence` validation ("Slug can't be blank").
    # Keep a unicode-safe slug instead of giving up.
    if base.blank?
      base = name.to_s
                 .downcase
                 .gsub(/[^\p{L}\p{M}\p{N}]+/, "-")
                 .gsub(/\A-+|-+\z/, "")
    end
    base = "space" if base.blank?

    candidate = base
    suffix = 1
    while self.class
              .with_discarded
              .where(user_id: user_id)
              .where.not(id: id)
              .exists?(slug: candidate)
      suffix += 1
      candidate = "#{base}-#{suffix}"
    end
    self.slug = candidate
  end
end
