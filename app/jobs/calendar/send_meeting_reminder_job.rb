# frozen_string_literal: true

# Delivers the T - lead_minutes push + in-app socket reminder for a scheduled
# Google Calendar meeting. Guards on expected_start_unix in UTC so rescheduled
# or canceled events never fire stale reminders, and uses OperationTracker to
# guarantee one notification per (event, start_unix).
class Calendar::SendMeetingReminderJob < ApplicationJob
  queue_as :notifications

  def perform(calendar_event_id, expected_start_unix)
    event = CalendarEvent.find_by(id: calendar_event_id)
    return if event.nil? || event.start_at.nil?

    connection = event.user&.google_calendar_connection
    return if connection.nil? || !connection.alerts_enabled?

    now_utc = Time.current.utc
    start_utc = event.start_at.utc
    return if start_utc.to_i != expected_start_unix.to_i || start_utc <= now_utc

    minutes_left = [ ((start_utc - now_utc) / 60.0).ceil, 1 ].max
    body = "\"#{event.title}\" starts in #{minutes_left} min. Tap to start recording."

    NotificationService::Center.notify(
      user_id: event.user_id,
      title: "Meeting starting soon",
      message: body,
      push_title: "Meeting starting soon",
      push_body: body,
      link: "/live-activity",
      clients: NotificationConstants::Client::DEFAULT,
      operation_id: "calendar_reminder:#{event.id}:#{expected_start_unix}",
      operation_type: NotificationConstants::OperationType::NOTIFICATION_DELIVERY,
      operation_status: NotificationConstants::OperationStatus::COMPLETED,
      data: {
        type: NotificationConstants::NotificationType::MEETING_REMINDER,
        calendar_event_id: event.id,
        title: event.title,
        start_at: start_utc.iso8601,
        meeting_url: event.meeting_url
      }.compact,
      send_socket: true,
      send_push: true
    )
  end
end
