# frozen_string_literal: true

# Registers (or rotates) a Google Calendar Events push watch channel so external
# meeting invites trigger instant webhooks instead of client polling.
class Calendar::RegisterWatchJob < ApplicationJob
  LOG_PREFIX = "[CALENDAR-WATCH]".freeze

  queue_as :default

  def perform(connection_id)
    connection = GoogleCalendarConnection.find_by(id: connection_id)
    return if connection.nil? || !connection.authorized?

    webhook_url = "#{AppConfig::SERVER_BASE_URL.to_s.chomp('/')}/webhooks/google_calendar"
    unless webhook_url.start_with?("https://")
      Rails.logger.info("#{LOG_PREFIX} Skipping watch registration for connection #{connection.id}: non-HTTPS SERVER_BASE_URL (#{webhook_url})")
      return
    end

    client = Google::CalendarClient.new(connection)
    if connection.watch_channel_id.present? && connection.watch_resource_id.present?
      client.stop_watch(
        channel_id: connection.watch_channel_id,
        resource_id: connection.watch_resource_id
      )
    end

    channel_id = SecureRandom.uuid
    token = SecureRandom.hex(32)
    response = client.watch_events(
      channel_id: channel_id,
      token: token,
      webhook_url: webhook_url
    )

    expiration_ms = response["expiration"].to_i
    expires_at = expiration_ms.positive? ? Time.at(expiration_ms / 1000.0).utc : 7.days.from_now.utc

    connection.update!(
      watch_channel_id: response["id"].presence || channel_id,
      watch_resource_id: response["resourceId"],
      watch_token: token,
      watch_expires_at: expires_at
    )
  rescue Google::CalendarClient::AuthError => e
    Rails.logger.warn("#{LOG_PREFIX} Auth failed registering watch for connection #{connection_id}: #{e.message}")
  end
end
