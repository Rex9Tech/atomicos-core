# app/models/google_calendar_connection.rb
#
# One server-side Google Calendar connection per user: the OAuth tokens the
# core uses to read/create events through the Calendar API, the alert
# preferences mirrored from the app, and the reminder dedupe map.
class GoogleCalendarConnection < ApplicationRecord
  belongs_to :user

  # NOTE: tokens are stored as-is for now — ActiveRecord::Encryption has no
  # configured credentials in this app yet. Re-enable `encrypts
  # :access_token, :refresh_token` once the active_record_encryption keys
  # are set up (credentials + every deploy env).

  # Reminder-ready once a refresh token is in hand — access tokens are
  # re-obtained from it just before they expire.
  def authorized?
    refresh_token.present?
  end

  def expired?
    expires_at.nil? || expires_at <= Time.current
  end

  def watch_expiring_soon?(window: 48.hours)
    watch_channel_id.blank? || watch_expires_at.nil? || watch_expires_at <= window.from_now
  end
end
