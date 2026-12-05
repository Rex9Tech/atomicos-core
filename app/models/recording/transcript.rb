# frozen_string_literal: true

# app/models/recording/transcript.rb
# Unified bite-size transcript slice belonging to a Recording (always handled as
# an ordered array across both short and multi-hour meetings).
class Recording::Transcript < ApplicationRecord
  self.table_name = "recording_transcripts"

  belongs_to :recording
  belongs_to :atom, optional: true

  validates :sequence_index,
            presence: true,
            numericality: { only_integer: true, greater_than_or_equal_to: 0 },
            uniqueness: { scope: :recording_id, conditions: -> { kept } }

  before_validation :sync_char_count

  scope :ordered, -> { order(sequence_index: :asc) }

  private

  def sync_char_count
    self.char_count = text.to_s.length
  end
end
