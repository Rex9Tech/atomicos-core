# app/models/atom.rb

class Atom < ApplicationRecord
  has_metadata Atom::Metadata

  belongs_to :user
  belongs_to :room, class_name: "Chat::Room", optional: true
  belongs_to :category, optional: true
  has_many :assets, as: :assetable, dependent: :destroy
  # The recording session this atom was finished from (meeting flow) - the
  # app targets POST /v1/recordings/:id/reprocess through it.
  has_one :recording
  has_many :transcripts, class_name: "Recording::Transcript", dependent: :destroy
  has_many :atom_contacts, dependent: :destroy
  has_many :contacts, through: :atom_contacts

  validates :title, presence: true
  validates :source, inclusion: { in: AtomConstants::Source::ALL }
  validates :status, inclusion: { in: AtomConstants::Status::ALL }
  validates :recording_status, inclusion: { in: AtomConstants::RecordingStatus::ALL }, allow_nil: true
  validates :share_token, uniqueness: true, allow_nil: true

  before_validation :assign_current_timezone, on: :create
  after_discard :clear_share_token

  scope :recent, -> { order(created_at: :desc) }
  scope :for_user, ->(user) { where(user: user) }
  scope :in_category, ->(category_id) { where(category_id: category_id) }

  def shared?
    share_token.present?
  end

  def enable_sharing!
    return self if shared?

    self.share_token = loop do
      candidate = SecureRandom.urlsafe_base64(18)
      break candidate unless Atom.with_discarded.exists?(share_token: candidate)
    end
    self.shared_at ||= Time.current
    save!
    self
  end

  def revoke_sharing!
    update!(share_token: nil, shared_at: nil)
  end

  private

  def clear_share_token
    self.class.with_discarded.where(id: id).update_all(share_token: nil, shared_at: nil)
    self.share_token = nil
    self.shared_at = nil
  end

  def assign_current_timezone
    metadata.timezone ||= Current.timezone if Current.timezone.present?
  end
end
