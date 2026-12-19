# frozen_string_literal: true

# app/models/ai/run.rb
module Ai
  class Run < ApplicationRecord
    self.table_name = "ai_runs"

    has_metadata Ai::Run::Metadata

    belongs_to :profile, class_name: "Ai::Profile", foreign_key: :ai_profile_id, optional: true
    belongs_to :user
    belongs_to :chat_message, class_name: "Chat::Message", optional: true

    validates :feature, presence: true, inclusion: { in: AiConstants::RunFeature::ALL }
    # Direct speech, diarization, OCR, and TTS runs have no LLM profile.
    validates :profile, presence: true, unless: -> { AiConstants::RunFeature::PROFILE_OPTIONAL.include?(feature) }
    validates :provider, presence: true, inclusion: { in: AiConstants::Provider::ALL + AiConstants::Provider::SPEECH_ONLY }
    validates :model, presence: true
    validates :status, presence: true, inclusion: { in: AiConstants::RunStatus::ALL }
  end
end
