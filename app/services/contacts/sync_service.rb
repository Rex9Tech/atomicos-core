# frozen_string_literal: true

# app/services/contacts/sync_service.rb
# Normalizes calendar/manual contact lists, upserts workspace Contact rows,
# attaches AtomContact rows, and resolves confirmed AtomicOS identities.
module Contacts
  class SyncService
    class << self
      def normalize_contacts(raw_contacts, owner_email: nil)
        owner = owner_email.to_s.strip.downcase
        seen = {}
        normalized = []

        Array(raw_contacts).each do |raw|
          entry = extract_entry(raw)
          next if entry.nil?
          next if entry[:is_current_user]
          next if owner.present? && entry[:email] == owner
          next if seen[entry[:email]]

          seen[entry[:email]] = true
          normalized << entry
          break if normalized.size >= ContactConstants::MAX_CONTACTS_PER_MEETING
        end

        normalized
      end

      def attach_to_atom!(atom:, contacts:, source: ContactConstants::Source::CALENDAR)
        return [] if atom.nil? || atom.user.nil?

        normalized = normalize_contacts(contacts, owner_email: atom.user.email)
        return [] if normalized.empty?

        emails = normalized.map { |entry| entry[:email] }
        matched_users = User.kept
                            .where("LOWER(email) IN (?) AND confirmed_at IS NOT NULL", emails)
                            .index_by { |user| user.email.downcase }

        met_at = atom.meeting_started_at || atom.created_at || Time.current
        effective_source = ContactConstants::Source::ALL.include?(source.to_s) ? source.to_s : ContactConstants::Source::CALENDAR
        attached = []

        normalized.each do |entry|
          contact = upsert_contact!(
            owner: atom.user,
            entry: entry,
            matched_user: matched_users[entry[:email]],
            met_at: met_at
          )

          atom_contact = atom.atom_contacts.with_discarded.find_or_initialize_by(contact: contact)
          atom_contact.undiscarded_at = Time.current if atom_contact.discarded?
          atom_contact.discarded_at = nil
          atom_contact.source = effective_source
          atom_contact.rsvp_status = entry[:rsvp_status] if entry[:rsvp_status].present?
          atom_contact.save!
          attached << atom_contact
        end

        total_contacts = atom.atom_contacts.kept.count + 1
        if total_contacts > atom.participants_count.to_i
          atom.update!(participants_count: total_contacts)
        end

        attached
      end

      def link_user!(user)
        return 0 unless user.present? && user.kept? && user.confirmed? && user.email.present?

        normalized_email = user.email.strip.downcase
        Contact.kept
               .where(email: normalized_email, linked_user_id: nil)
               .where.not(user_id: user.id)
               .update_all(linked_user_id: user.id, updated_at: Time.current)
      end

      private

      def extract_entry(raw)
        return nil unless raw.respond_to?(:to_h) || raw.is_a?(Hash)

        hash = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
        symbolized = hash.stringify_keys
        email = symbolized["email"].to_s.strip.downcase
        return nil if email.blank? || !email.match?(URI::MailTo::EMAIL_REGEXP)

        name = symbolized["name"].to_s.strip.presence
        raw_status = symbolized["rsvp_status"].to_s.strip.downcase
        rsvp_status = ContactConstants::RsvpStatus::ALL.include?(raw_status) ? raw_status : nil
        is_current_user = ActiveModel::Type::Boolean.new.cast(symbolized["is_current_user"]) == true

        {
          "email" => email,
          "name" => name&.first(ContactConstants::MAX_DISPLAY_NAME_LENGTH),
          "rsvp_status" => rsvp_status,
          "is_current_user" => is_current_user
        }.symbolize_keys
      end

      def upsert_contact!(owner:, entry:, matched_user:, met_at:)
        contact = owner.contacts.with_discarded.find_or_initialize_by(email: entry[:email])
        if contact.discarded?
          contact.discarded_at = nil
          contact.undiscarded_at = Time.current
        end

        if entry[:name].present? && should_update_display_name?(contact.display_name, entry[:name])
          contact.display_name = entry[:name]
        end

        if matched_user && matched_user.id != owner.id && contact.linked_user_id.blank?
          contact.linked_user_id = matched_user.id
        end

        if contact.last_met_at.nil? || (met_at && met_at > contact.last_met_at)
          contact.last_met_at = met_at
        end

        contact.save!
        contact
      end

      def should_update_display_name?(existing_name, candidate_name)
        current = existing_name.to_s.strip
        return true if current.blank?

        !current.include?(" ") && candidate_name.include?(" ")
      end
    end
  end
end
