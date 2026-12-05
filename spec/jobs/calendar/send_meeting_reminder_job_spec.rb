# frozen_string_literal: true

require "rails_helper"

RSpec.describe Calendar::SendMeetingReminderJob do
  let(:user) { create(:user) }
  let!(:connection) do
    GoogleCalendarConnection.create!(
      user: user,
      google_email: user.email,
      refresh_token: "refresh-token",
      alerts_enabled: true,
      alert_lead_minutes: 10
    )
  end

  it "sends push + socket notification with /live-activity link and deterministic operation_id" do
    start_utc = 9.minutes.from_now.utc.change(usec: 0)
    event = CalendarEvent.create!(
      user: user,
      title: "Design Review",
      source: "google_calendar",
      external_id: "evt-100",
      meeting_url: "https://meet.google.com/xyz",
      start_at: start_utc
    )

    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(event.id, start_utc.to_i)

    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Meeting starting soon",
        link: "/live-activity",
        operation_id: "calendar_reminder:#{event.id}:#{start_utc.to_i}",
        operation_type: NotificationConstants::OperationType::NOTIFICATION_DELIVERY,
        operation_status: NotificationConstants::OperationStatus::COMPLETED,
        send_socket: true,
        send_push: true,
        data: hash_including(
          type: NotificationConstants::NotificationType::MEETING_REMINDER,
          calendar_event_id: event.id,
          start_at: start_utc.iso8601
        )
      )
    )
  end

  it "skips stale reminder jobs when the meeting start_at was rescheduled" do
    start_utc = 30.minutes.from_now.utc.change(usec: 0)
    event = CalendarEvent.create!(
      user: user,
      title: "Rescheduled Sync",
      source: "google_calendar",
      external_id: "evt-101",
      start_at: start_utc
    )

    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(event.id, (start_utc - 15.minutes).to_i)
    expect(NotificationService::Center).not_to have_received(:notify)
  end
end
