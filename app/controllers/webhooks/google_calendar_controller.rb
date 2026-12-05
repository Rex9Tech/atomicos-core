# frozen_string_literal: true

# Public push webhook receiver for Google Calendar Events watch channels.
# Google posts X-Goog-Channel-ID, X-Goog-Channel-Token, and
# X-Goog-Resource-State whenever events on the user's primary calendar change.
class Webhooks::GoogleCalendarController < ActionController::API
  LOG_PREFIX = "[GOOGLE-CALENDAR-WEBHOOK]".freeze

  def create
    channel_id = request.headers["X-Goog-Channel-ID"].to_s
    channel_token = request.headers["X-Goog-Channel-Token"].to_s
    resource_state = request.headers["X-Goog-Resource-State"].to_s

    connection = GoogleCalendarConnection.find_by(watch_channel_id: channel_id) if channel_id.present?
    if connection.nil? || !valid_channel_token?(connection.watch_token, channel_token)
      head :unauthorized
      return
    end

    if resource_state != "sync" && connection.authorized?
      Calendar::SyncGoogleEventsJob.perform_later(connection.id)
    end

    head :ok
  end

  private

  def valid_channel_token?(expected, actual)
    expected_str = expected.to_s
    actual_str = actual.to_s
    return false if expected_str.empty? || actual_str.empty?
    return false if expected_str.bytesize != actual_str.bytesize

    ActiveSupport::SecurityUtils.secure_compare(expected_str, actual_str)
  end
end
