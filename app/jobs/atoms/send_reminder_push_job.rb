# frozen_string_literal: true

# Delivers smart push notifications for all follow-up meetings, tasks, and
# casual commitments extracted into atom.metadata["reminders"] (exact times or
# random-in-window local-timezone slots), even when no calendar event exists.
class Atoms::SendReminderPushJob < ApplicationJob
  queue_as :notifications

  # Fuzzy reminders fire right at due_at (remind_at == due_at), so queue latency
  # of even a couple seconds would falsely drop them without a delivery grace window.
  SCHEDULE_GRACE_PERIOD = 5.minutes
  DELIVERY_GRACE_PERIOD = 1.hour

  def self.schedule_for(atom)
    return if atom.nil?
    return if atom.user&.preferences&.alerts_enabled == false

    now_utc = Time.current.utc
    reminders = Array(atom.metadata.reminders)

    reminders.each do |reminder|
      next unless reminder.is_a?(Hash)
      next unless Atom::Metadata.reminder_status_for(reminder) == AtomConstants::ReminderStatus::CONFIRMED
      next if reminder[AtomConstants::ReminderKey::COMPLETED] == true

      reminder_id = reminder[AtomConstants::ReminderKey::ID].to_s
      remind_at = parse_utc(reminder[AtomConstants::ReminderKey::REMIND_AT])
      due_at = parse_utc(reminder[AtomConstants::ReminderKey::DUE_AT]) || remind_at
      next if reminder_id.blank? || remind_at.nil? || due_at <= now_utc - SCHEDULE_GRACE_PERIOD

      remind_unix = remind_at.to_i
      if remind_at <= now_utc
        perform_later(atom.id, reminder_id, remind_unix)
      else
        set(wait_until: remind_at).perform_later(atom.id, reminder_id, remind_unix)
      end
    end
  end

  def perform(atom_id, reminder_id, expected_remind_unix)
    atom = Atom.find_by(id: atom_id)
    return if atom.nil?
    return if atom.user&.preferences&.alerts_enabled == false

    reminder = Array(atom.metadata.reminders).find do |entry|
      entry.is_a?(Hash) && entry[AtomConstants::ReminderKey::ID].to_s == reminder_id.to_s
    end
    return if reminder.nil?
    return unless Atom::Metadata.reminder_status_for(reminder) == AtomConstants::ReminderStatus::CONFIRMED
    return if reminder[AtomConstants::ReminderKey::COMPLETED] == true

    remind_at = self.class.parse_utc(reminder[AtomConstants::ReminderKey::REMIND_AT])
    due_at = self.class.parse_utc(reminder[AtomConstants::ReminderKey::DUE_AT]) || remind_at
    now_utc = Time.current.utc
    return if remind_at.nil? || remind_at.to_i != expected_remind_unix.to_i
    return if now_utc > due_at + DELIVERY_GRACE_PERIOD

    is_meeting = reminder[AtomConstants::ReminderKey::KIND].to_s == AtomConstants::ReminderKind::MEETING
    reminder_title = reminder[AtomConstants::ReminderKey::TITLE].to_s.strip.presence || atom.title
    push_title, body = NotificationService::Center.with_user_locale(atom.user, locale: atom.metadata&.locale) do
      if is_meeting
        [
          MessageService::Notification.t(MessageService::Notification::ATOM_REMINDER_MEETING_TITLE),
          MessageService::Notification.t(
            MessageService::Notification::ATOM_REMINDER_MEETING_BODY,
            reminder_title: reminder_title,
            atom_title: atom.title
          )
        ]
      else
        [
          MessageService::Notification.t(MessageService::Notification::ATOM_REMINDER_TASK_TITLE),
          MessageService::Notification.t(
            MessageService::Notification::ATOM_REMINDER_TASK_BODY,
            atom_title: atom.title,
            reminder_title: reminder_title
          )
        ]
      end
    end
    link = is_meeting ? "/live-activity" : "/atoms/#{atom.id}"

    NotificationService::Center.notify(
      user_id: atom.user_id,
      title: push_title,
      message: body,
      push_title: push_title,
      push_body: body,
      link: link,
      clients: NotificationConstants::Client::DEFAULT,
      operation_id: "atom_reminder:#{atom.id}:#{reminder_id}:#{expected_remind_unix}",
      operation_type: NotificationConstants::OperationType::NOTIFICATION_DELIVERY,
      operation_status: NotificationConstants::OperationStatus::COMPLETED,
      data: {
        type: NotificationConstants::NotificationType::MEETING_REMINDER,
        atom_id: atom.id,
        reminder_id: reminder_id,
        kind: reminder[AtomConstants::ReminderKey::KIND],
        title: reminder_title,
        start_at: due_at.iso8601
      },
      send_socket: true,
      send_push: true
    )
  end

  def self.parse_utc(value)
    return nil if value.blank?

    Time.zone.parse(value.to_s)&.utc
  rescue ArgumentError
    nil
  end
end
