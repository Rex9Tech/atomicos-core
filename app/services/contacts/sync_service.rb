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

      def upsert_from_speaker!(atom:, display_name:, email: nil, speaker_label: nil, source: ContactConstants::Source::MANUAL)
        return nil if atom.nil? || atom.user.nil?

        clean_name = display_name.to_s.strip.first(ContactConstants::MAX_DISPLAY_NAME_LENGTH)
        clean_email = email.to_s.strip.downcase.presence
        clean_email = nil unless clean_email&.match?(URI::MailTo::EMAIL_REGEXP)

        return nil if clean_name.blank? && clean_email.blank?
        return nil if clean_name.present? && SpeechService::SpeakerNamer.placeholder?(clean_name)

        owner = atom.user
        return nil if clean_email.present? && clean_email == owner.email.to_s.strip.downcase
        return nil if clean_email.blank? && owner.name.present? && clean_name.casecmp?(owner.name.strip)

        matched_user = if clean_email.present?
          User.kept.where.not(confirmed_at: nil).find_by("LOWER(email) = ?", clean_email)
        end

        contact = find_or_initialize_speaker_contact(
          owner: owner,
          atom: atom,
          email: clean_email,
          display_name: clean_name,
          speaker_label: speaker_label
        )
        restore_discarded_contact(contact)
        if clean_email.present?
          existing_owner_contact = owner.contacts.with_discarded.find_by("LOWER(email) = ?", clean_email)
          if existing_owner_contact.nil? || existing_owner_contact.id == contact.id
            contact.email = clean_email
          end
        end
        if clean_name.present? && should_update_display_name?(contact.display_name, clean_name)
          contact.display_name = clean_name
        end
        if matched_user && matched_user.id != owner.id
          contact.linked_user_id = matched_user.id
        end

        met_at = atom.meeting_started_at || atom.created_at || Time.current
        if contact.last_met_at.nil? || (met_at && met_at > contact.last_met_at)
          contact.last_met_at = met_at
        end
        contact.save!

        effective_source = ContactConstants::Source::ALL.include?(source.to_s) ? source.to_s : ContactConstants::Source::MANUAL
        atom_contact = atom.atom_contacts.with_discarded.find_or_initialize_by(contact: contact)
        atom_contact.undiscarded_at = Time.current if atom_contact.discarded?
        atom_contact.discarded_at = nil
        atom_contact.source = effective_source if atom_contact.new_record? || atom_contact.source.blank?
        resolved_label = speaker_label.to_s.strip.presence || clean_name.presence || contact.resolved_display_name
        atom_contact.speaker_label = resolved_label if resolved_label.present?
        atom_contact.save!

        total_contacts = atom.atom_contacts.kept.count + 1
        if total_contacts > atom.participants_count.to_i
          atom.update!(participants_count: total_contacts)
        end

        contact
      end

      def link_named_people!(atom:, names:, source: ContactConstants::Source::MENTION)
        return [] if atom.nil? || atom.user.nil?

        owner = atom.user
        owner_email = owner.email.to_s.strip.downcase
        owner_name = owner.name.to_s.strip
        met_at = atom.meeting_started_at || atom.created_at || Time.current
        effective_source = ContactConstants::Source::ALL.include?(source.to_s) ? source.to_s : ContactConstants::Source::MENTION

        candidates = Array(names).filter_map { |raw| raw.to_s.strip.first(ContactConstants::MAX_DISPLAY_NAME_LENGTH).presence }.uniq(&:downcase)
        return [] if candidates.empty?

        kept_contacts = owner.contacts.kept.includes(:linked_user).to_a
        attached = []

        candidates.each do |candidate|
          next if SpeechService::SpeakerNamer.placeholder?(candidate)
          next if owner_name.present? && candidate.casecmp?(owner_name)
          next if owner_email.present? && candidate.downcase == owner_email

          contact = match_named_contact(owner: owner, kept_contacts: kept_contacts, candidate: candidate)
          restore_discarded_contact(contact)
          if contact.last_met_at.nil? || (met_at && met_at > contact.last_met_at)
            contact.last_met_at = met_at
          end
          contact.save!
          kept_contacts << contact unless kept_contacts.any? { |existing| existing.id == contact.id }

          atom_contact = atom.atom_contacts.with_discarded.find_or_initialize_by(contact: contact)
          atom_contact.undiscarded_at = Time.current if atom_contact.discarded?
          atom_contact.discarded_at = nil
          atom_contact.source = effective_source if atom_contact.new_record? || atom_contact.source.blank?
          atom_contact.save!
          attached << atom_contact
        end

        total_contacts = atom.atom_contacts.kept.count + 1
        if total_contacts > atom.participants_count.to_i
          atom.update!(participants_count: total_contacts)
        end

        attached
      rescue StandardError => e
        Rails.logger.warn("[Contacts::SyncService] link_named_people! failed for atom #{atom&.id}: #{e.message}")
        []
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

      def find_or_initialize_speaker_contact(owner:, atom:, email:, display_name:, speaker_label: nil)
        if email.present?
          existing_by_email = owner.contacts.with_discarded.find_by("LOWER(email) = ?", email)
          return existing_by_email if existing_by_email
        end

        normalized_label = speaker_label.to_s.strip.presence&.downcase || display_name.to_s.strip.presence&.downcase
        if atom.present? && normalized_label.present?
          labeled_atom_contact = atom.atom_contacts.kept.includes(:contact)
                                     .find { |ac| ac.speaker_label.to_s.strip.downcase == normalized_label }
          return labeled_atom_contact.contact if labeled_atom_contact&.contact.present?
        end

        if display_name.present?
          existing_without_email = owner.contacts.with_discarded
                                        .where(email: nil)
                                        .find_by("LOWER(display_name) = ?", display_name.downcase)
          return existing_without_email if existing_without_email
          if email.blank?
            existing_named = owner.contacts.with_discarded
                                  .find_by("LOWER(display_name) = ?", display_name.downcase)
            return existing_named if existing_named
          end
        end

        owner.contacts.new(email: email, display_name: display_name)
      end

      def restore_discarded_contact(contact)
        return unless contact.discarded?

        contact.discarded_at = nil
        contact.undiscarded_at = Time.current
      end

      def upsert_contact!(owner:, entry:, matched_user:, met_at:)
        contact = owner.contacts.with_discarded.find_by(email: entry[:email])
        if contact.nil? && entry[:name].present?
          contact = owner.contacts.with_discarded
                         .where(email: nil)
                         .find_by("LOWER(display_name) = ?", entry[:name].downcase)
        end
        contact ||= owner.contacts.new(email: entry[:email])
        contact.email = entry[:email] if contact.email.blank?
        restore_discarded_contact(contact)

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

      def match_named_contact(owner:, kept_contacts:, candidate:)
        email_match = candidate.match(/\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/i)&.to_s&.downcase
        if email_match.present?
          existing = owner.contacts.with_discarded.find_by("LOWER(email) = ?", email_match)
          return existing if existing

          matched_user = User.kept.where.not(confirmed_at: nil).find_by("LOWER(email) = ?", email_match)
          display = candidate.sub(email_match, "").gsub(/[<>()]/, "").strip.presence
          return owner.contacts.new(email: email_match, display_name: display, linked_user: matched_user)
        end

        lowered = candidate.downcase
        exact = kept_contacts.find do |contact|
          contact.display_name.to_s.strip.downcase == lowered ||
            contact.resolved_display_name.to_s.strip.downcase == lowered
        end
        return exact if exact

        # Safe unambiguous first-name match against existing contacts (e.g. "Harris" -> "Harris Htun").
        unless lowered.include?(" ")
          first_name_matches = kept_contacts.select do |contact|
            contact.resolved_display_name.to_s.strip.downcase.split(/\s+/).first == lowered
          end
          return first_name_matches.first if first_name_matches.one?
        end

        owner.contacts.with_discarded.find_by("LOWER(display_name) = ?", lowered) ||
          owner.contacts.new(display_name: candidate)
      end

      def should_update_display_name?(existing_name, candidate_name)
        current = existing_name.to_s.strip
        return true if current.blank?

        !current.include?(" ") && candidate_name.include?(" ")
      end
    end
  end
end
