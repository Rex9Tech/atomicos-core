# frozen_string_literal: true

# app/serializers/atom_serializer.rb

class AtomSerializer < ApplicationSerializer
  attributes :id, :title, :source, :status, :duration_secs, :participants_count,
             :summary_blocks, :transcript_segments, :note, :room_id,
             :recording_status, :metadata, :keywords, :entities,
             :category_id, :meeting_started_at, :meeting_ended_at,
             :share_token, :shared_at,
             :created_at, :updated_at, :recording_id

  attribute :metadata do |object|
    hash = object.metadata.to_h
    reminders_key = AtomConstants::MetadataKey::REMINDERS
    if hash[reminders_key].is_a?(Array)
      hash[reminders_key] = hash[reminders_key].each_with_index.map do |item, idx|
        next item unless item.is_a?(Hash)

        item.merge(
          AtomConstants::ReminderKey::ID => Atom::Metadata.reminder_id_for(item, idx),
          AtomConstants::ReminderKey::STATUS => Atom::Metadata.reminder_status_for(item)
        )
      end
    end
    hash
  end

  attribute :share_url do |object|
    object.share_token.present? ? AppConfig.client_url(AtomConstants::Share.path_for(object.share_token)) : nil
  end

  attribute :contacts do |object|
    rows = if object.association(:atom_contacts).loaded?
      object.atom_contacts
    else
      object.atom_contacts.includes(contact: :linked_user)
    end
    rows.filter_map do |atom_contact|
      contact = atom_contact.contact
      next if contact.nil? || contact.discarded?

      {
        id: atom_contact.id,
        contact_id: contact.id,
        display_name: contact.resolved_display_name,
        email: contact.email,
        avatar_url: contact.resolved_avatar_url,
        source: atom_contact.source,
        rsvp_status: atom_contact.rsvp_status,
        speaker_label: atom_contact.speaker_label,
        linked: contact.linked?,
        has_voice_profile: contact.has_voice_profile?
      }
    end
  end

  attribute :assets, if: proc { |_object, params| params && params[:include_assets] } do |object|
    object.assets.map { |asset| AssetSerializer.record_attributes(asset) }
  end

  # The recording session behind this atom (meeting flow) - the app uses it
  # to retry a summary that never landed.
  def recording_id
    object.recording&.id
  end
end
