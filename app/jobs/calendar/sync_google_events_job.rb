# frozen_string_literal: true

# Incrementally syncs Google Calendar events into calendar_events in UTC and
# schedules exact T - alert_lead_minutes reminders on Solid Queue (Waka).
class Calendar::SyncGoogleEventsJob < ApplicationJob
  LOG_PREFIX = "[CALENDAR-SYNC]".freeze
  SOURCE = "google_calendar".freeze

  queue_as :default

  retry_on RestClient::ExceptionWithResponse, wait: 30.seconds, attempts: 3

  def perform(connection_id)
    connection = GoogleCalendarConnection.find_by(id: connection_id)
    return if connection.nil? || !connection.authorized?

    client = Google::CalendarClient.new(connection)
    sync_result = fetch_with_token_recovery(client, connection)

    sync_result[:items].each do |item|
      process_item(connection, item)
    end

    updates = { last_synced_at: Time.current.utc }
    updates[:sync_token] = sync_result[:next_sync_token] if sync_result[:next_sync_token].present?
    connection.update!(updates)
  rescue Google::CalendarClient::AuthError => e
    Rails.logger.warn("#{LOG_PREFIX} Auth failed for connection #{connection_id}: #{e.message}")
  end

  private

  def fetch_with_token_recovery(client, connection)
    client.sync_events(
      sync_token: connection.sync_token,
      time_min: Time.current.utc,
      time_max: 7.days.from_now.utc
    )
  rescue Google::CalendarClient::SyncTokenExpiredError
    connection.update!(sync_token: nil)
    client.sync_events(
      sync_token: nil,
      time_min: Time.current.utc,
      time_max: 7.days.from_now.utc
    )
  end

  def process_item(connection, item)
    external_id = item["id"].to_s.strip
    return if external_id.empty?

    existing = CalendarEvent.with_discarded.find_by(
      user_id: connection.user_id,
      source: SOURCE,
      external_id: external_id
    )

    if item["status"] == "cancelled" || item["all_day"] || item["start_at_utc"].nil?
      existing&.discard if existing && !existing.discarded?
      return
    end

    event = existing || CalendarEvent.new(
      user_id: connection.user_id,
      source: SOURCE,
      external_id: external_id
    )
    event.assign_attributes(
      title: item["title"],
      start_at: item["start_at_utc"],
      end_at: item["end_at_utc"],
      description: item["description"],
      meeting_url: item["link"],
      status: CalendarConstants::Status::SCHEDULED,
      discarded_at: nil
    )
    event.save!

    schedule_reminder(connection, event)
  end

  def schedule_reminder(connection, event)
    return unless connection.alerts_enabled? && event.start_at.present?

    start_utc = event.start_at.utc
    return if start_utc <= Time.current.utc

    reminder_at_utc = start_utc - connection.alert_lead_minutes.minutes
    start_unix = start_utc.to_i

    if reminder_at_utc <= Time.current.utc
      Calendar::SendMeetingReminderJob.perform_later(event.id, start_unix)
    else
      Calendar::SendMeetingReminderJob
        .set(wait_until: reminder_at_utc)
        .perform_later(event.id, start_unix)
    end
  end
end
