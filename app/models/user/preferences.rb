# frozen_string_literal: true

# app/models/user/preferences.rb
# Deterministic preferences contract stored on users.preferences.
class User
  class Preferences < ApplicationMetadata
    MIN_LEAD_MINUTES = 1
    MAX_LEAD_MINUTES = 1_440
    DEFAULT_LEAD_MINUTES = 30

    # Master toggle for smart push reminders and meeting follow-up notifications.
    attribute :alerts_enabled, :boolean, default: true

    # Minutes before an exact scheduled meeting reminder when the push notification fires.
    attribute :alert_lead_minutes, :integer, default: DEFAULT_LEAD_MINUTES

    # Preferred UI/notification locale ("en" or "my"), synced from client settings.
    attribute :locale, :string

    validates :alert_lead_minutes,
              numericality: {
                only_integer: true,
                greater_than_or_equal_to: MIN_LEAD_MINUTES,
                less_than_or_equal_to: MAX_LEAD_MINUTES
              },
              allow_nil: true

    validates :locale,
              inclusion: { in: LocaleService::SUPPORTED },
              allow_nil: true
  end
end
