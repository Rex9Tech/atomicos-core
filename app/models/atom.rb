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

  validates :title, presence: true
  validates :source, inclusion: { in: AtomConstants::Source::ALL }
  validates :status, inclusion: { in: AtomConstants::Status::ALL }
  validates :recording_status, inclusion: { in: AtomConstants::RecordingStatus::ALL }, allow_nil: true

  before_validation :assign_current_timezone, on: :create

  scope :recent, -> { order(created_at: :desc) }
  scope :for_user, ->(user) { where(user: user) }
  scope :in_category, ->(category_id) { where(category_id: category_id) }

  private

  def assign_current_timezone
    metadata.timezone ||= Current.timezone if Current.timezone.present?
  end
end
