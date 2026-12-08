# app/models/recording.rb

class Recording < ApplicationRecord
  has_metadata Recording::Metadata

  belongs_to :user
  belongs_to :atom, optional: true
  has_many :transcripts, class_name: "Recording::Transcript", dependent: :destroy

  validates :title, presence: true
  validates :status, inclusion: { in: RecordingConstants::Status::ALL }

  scope :recent, -> { order(created_at: :desc) }
  scope :for_user, ->(user) { where(user: user) }
end
