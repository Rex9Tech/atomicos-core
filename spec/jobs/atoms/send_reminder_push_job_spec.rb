# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::SendReminderPushJob do
  let(:user) { create(:user) }

  it "schedules all future reminders in atom.metadata['reminders'] and delivers exact/task pushes" do
    due_meeting = 2.hours.from_now.utc.change(usec: 0)
    remind_meeting = due_meeting - 30.minutes
    due_task = 4.hours.from_now.utc.change(usec: 0)
    remind_task = due_task

    atom = Atom.create!(
      user: user,
      title: "Product & Home Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_1",
            "title" => "Board Sync",
            "kind" => "meeting",
            "window" => "exact",
            "due_at" => due_meeting.iso8601,
            "remind_at" => remind_meeting.iso8601
          },
          {
            "id" => "rem_2",
            "title" => "Sweep the floor",
            "kind" => "task",
            "window" => "morning",
            "due_at" => due_task.iso8601,
            "remind_at" => remind_task.iso8601
          }
        ]
      }
    )

    expect do
      described_class.schedule_for(atom)
    end.to have_enqueued_job(described_class).with(atom.id, "rem_1", remind_meeting.to_i)
      .and have_enqueued_job(described_class).with(atom.id, "rem_2", remind_task.to_i)

    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "rem_1", remind_meeting.to_i)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Follow-up meeting reminder",
        link: "/live-activity",
        operation_id: "atom_reminder:#{atom.id}:rem_1:#{remind_meeting.to_i}",
        send_socket: true,
        send_push: true,
        data: hash_including(
          type: NotificationConstants::NotificationType::MEETING_REMINDER,
          atom_id: atom.id,
          reminder_id: "rem_1",
          kind: "meeting",
          start_at: due_meeting.iso8601
        )
      )
    )

    described_class.perform_now(atom.id, "rem_2", remind_task.to_i)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Smart reminder",
        link: "/atoms/#{atom.id}",
        operation_id: "atom_reminder:#{atom.id}:rem_2:#{remind_task.to_i}",
        send_socket: true,
        send_push: true,
        data: hash_including(
          reminder_id: "rem_2",
          kind: "task",
          title: "Sweep the floor"
        )
      )
    )
  end

  it "skips stale jobs when reminder timestamp changed" do
    due_utc = 40.minutes.from_now.utc.change(usec: 0)
    atom = Atom.create!(
      user: user,
      title: "Partner Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_1",
            "title" => "Follow up",
            "kind" => "meeting",
            "due_at" => due_utc.iso8601,
            "remind_at" => (due_utc - 10.minutes).iso8601
          }
        ]
      }
    )

    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "rem_1", (due_utc - 20.minutes).to_i)
    expect(NotificationService::Center).not_to have_received(:notify)
  end

  it "skips proposed and dismissed reminders in both schedule_for and perform_now" do
    due_utc = 1.hour.from_now.utc.change(usec: 0)
    atom = Atom.create!(
      user: user,
      title: "Unconfirmed Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_1",
            "title" => "Pending confirmation",
            "kind" => "task",
            "status" => AtomConstants::ReminderStatus::PROPOSED,
            "due_at" => due_utc.iso8601,
            "remind_at" => due_utc.iso8601
          },
          {
            "id" => "rem_2",
            "title" => "Dismissed item",
            "kind" => "task",
            "status" => AtomConstants::ReminderStatus::DISMISSED,
            "due_at" => due_utc.iso8601,
            "remind_at" => due_utc.iso8601
          }
        ]
      }
    )

    expect { described_class.schedule_for(atom) }.not_to have_enqueued_job(described_class)

    allow(NotificationService::Center).to receive(:notify)
    described_class.perform_now(atom.id, "rem_1", due_utc.to_i)
    described_class.perform_now(atom.id, "rem_2", due_utc.to_i)
    expect(NotificationService::Center).not_to have_received(:notify)
  end

  it "skips reminders when user disabled alerts in preferences" do
    user.preferences.alerts_enabled = false
    user.save!
    due_utc = 45.minutes.from_now.utc.change(usec: 0)
    remind_utc = due_utc - 30.minutes
    atom = Atom.create!(
      user: user,
      title: "Muted Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_1",
            "title" => "Muted call",
            "kind" => "meeting",
            "due_at" => due_utc.iso8601,
            "remind_at" => remind_utc.iso8601
          }
        ]
      }
    )

    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "rem_1", remind_utc.to_i)
    expect(NotificationService::Center).not_to have_received(:notify)
  end

  it "delivers fuzzy reminders right after due_at within the grace window and skips stale expired ones" do
    just_fired_due = 5.seconds.ago.utc.change(usec: 0)
    expired_due = 2.hours.ago.utc.change(usec: 0)

    atom = Atom.create!(
      user: user,
      title: "Grace Window Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_1",
            "title" => "Sweep the floor",
            "kind" => "task",
            "window" => "morning",
            "due_at" => just_fired_due.iso8601,
            "remind_at" => just_fired_due.iso8601
          },
          {
            "id" => "rem_2",
            "title" => "Old expired chore",
            "kind" => "task",
            "window" => "morning",
            "due_at" => expired_due.iso8601,
            "remind_at" => expired_due.iso8601
          }
        ]
      }
    )

    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "rem_1", just_fired_due.to_i)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        operation_id: "atom_reminder:#{atom.id}:rem_1:#{just_fired_due.to_i}",
        data: hash_including(title: "Sweep the floor")
      )
    ).once

    described_class.perform_now(atom.id, "rem_2", expired_due.to_i)
    expect(NotificationService::Center).to have_received(:notify).once
  end

  it "skips completed reminders in both schedule_for and perform_now" do
    due_utc = 45.minutes.from_now.utc.change(usec: 0)
    remind_utc = due_utc - 15.minutes
    atom = Atom.create!(
      user: user,
      title: "Completed Task Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_done",
            "title" => "Send deck",
            "kind" => "task",
            "completed" => true,
            "due_at" => due_utc.iso8601,
            "remind_at" => remind_utc.iso8601
          }
        ]
      }
    )

    expect do
      described_class.schedule_for(atom)
    end.not_to have_enqueued_job(described_class)

    allow(NotificationService::Center).to receive(:notify)
    described_class.perform_now(atom.id, "rem_done", remind_utc.to_i)
    expect(NotificationService::Center).not_to have_received(:notify)
  end

  it "uses user.preferences.locale when delivering scheduled smart reminder notifications" do
    user.preferences.locale = "my"
    user.save!
    due_utc = 45.minutes.from_now.utc.change(usec: 0)
    remind_utc = due_utc - 30.minutes

    atom = Atom.create!(
      user: user,
      title: "Product Roadmap",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::COMPLETED,
      metadata: {
        "reminders" => [
          {
            "id" => "rem_my",
            "title" => "Design check-in",
            "kind" => "meeting",
            "due_at" => due_utc.iso8601,
            "remind_at" => remind_utc.iso8601
          }
        ]
      }
    )

    allow(NotificationService::Center).to receive(:notify)
    described_class.perform_now(atom.id, "rem_my", remind_utc.to_i)

    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "နောက်ဆက်တွဲ အစည်းအဝေး သတိပေးချက်",
        push_body: '"Product Roadmap" တွင် "Design check-in" ကို ဖော်ပြခဲ့ပါသည်။ မှတ်တမ်းတင်ရန် နှိပ်ပါ။'
      )
    )
  end
end
