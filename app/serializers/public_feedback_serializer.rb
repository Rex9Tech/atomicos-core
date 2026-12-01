# app/serializers/public_feedback_serializer.rb
#
# Public-safe projection of curated user feedback for the landing page.
# Intentionally omits user_email, admin_notes, device telemetry, and metadata.
class PublicFeedbackSerializer < ApplicationSerializer
  set_type :feedback

  attributes :id,
             :content,
             :rating,
             :category,
             :created_at

  attribute :user_name do |feedback|
    feedback.user&.name.presence || feedback.user&.username.presence
  end
end
