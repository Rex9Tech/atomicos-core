# frozen_string_literal: true

# app/serializers/shared_atom_serializer.rb
class SharedAtomSerializer < ApplicationSerializer
  attributes :title, :source, :duration_secs

  attribute :meeting_started_at do |object|
    object.meeting_started_at&.iso8601
  end

  attribute :created_at do |object|
    object.created_at.iso8601
  end

  attribute :shared_at do |object|
    object.shared_at&.iso8601
  end

  attribute :summary_blocks do |object|
    object.summary_blocks || []
  end

  attribute :keywords do |object|
    object.keywords || []
  end

  attribute :reminders do |object|
    Array(object.metadata&.reminders).each_with_index.filter_map do |item, idx|
      next unless item.is_a?(Hash)
      status = Atom::Metadata.reminder_status_for(item)
      next if status == AtomConstants::ReminderStatus::DISMISSED

      {
        id: Atom::Metadata.reminder_id_for(item, idx),
        title: item[AtomConstants::ReminderKey::TITLE],
        kind: item[AtomConstants::ReminderKey::KIND],
        status: status,
        date: item[AtomConstants::ReminderKey::DATE],
        time: item[AtomConstants::ReminderKey::TIME],
        due_at: item[AtomConstants::ReminderKey::DUE_AT],
        completed: item[AtomConstants::ReminderKey::COMPLETED] == true
      }.compact
    end
  end
end
