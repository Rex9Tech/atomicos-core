# frozen_string_literal: true

module Atoms
  # Shared speaker-identity and diarization coverage helpers used by both
  # post-finish meeting diarization and uploaded/caption-off audio processing.
  class SpeakerVoiceContext
    class << self
      def owner_display_name(user)
        return nil if user.nil?

        user.name.to_s.strip.presence || user.username.to_s.strip.presence
      end

      def truncated_or_blank_segments?(atom, segments)
        return true if segments.blank?

        expected_secs = atom.duration_secs.to_f
        return false if expected_secs < 60

        max_end = segments.filter_map { |seg| seg[:end_s]&.to_f }.max.to_f
        max_end.positive? && max_end < (expected_secs * 0.35)
      end

      def workspace_voice_contacts_for(atom, limit:)
        return [] if atom.user.nil?

        atom.user.contacts.kept
            .left_joins(:linked_user)
            .where(
              "contacts.voice_sample IS NOT NULL OR " \
              "(users.voice_sample IS NOT NULL AND users.discarded_at IS NULL AND users.confirmed_at IS NOT NULL)"
            )
            .includes(:linked_user)
            .recent
            .limit(limit)
            .to_a
      end

      def known_speakers_for(atom)
        attached_contacts = atom.atom_contacts.includes(contact: :linked_user).filter_map do |atom_contact|
          contact = atom_contact.contact
          next if contact.nil? || contact.discarded?

          contact.resolved_display_name.to_s.strip.presence
        end
        workspace_voice_contacts = workspace_voice_contacts_for(atom, limit: SpeechService::Diarizer::MAX_SPEAKERS)
                                   .filter_map { |c| c.resolved_display_name.to_s.strip.presence }

        ([ owner_display_name(atom.user) ] + attached_contacts + workspace_voice_contacts).compact.uniq(&:downcase)
      end

      def reference_samples_for(atom)
        max_samples = SpeechService::Diarizer::MAX_SPEAKERS - 1
        samples = []
        seen_labels = Set.new

        if atom.user&.voice_sample.present?
          owner_label = owner_display_name(atom.user)
          pcm = owner_label.present? ? SpeechService::VoiceSampleService.decode_to_pcm(atom.user.voice_sample) : nil
          if pcm.present?
            seen_labels << owner_label.downcase
            samples << { label: owner_label, pcm: pcm }
          end
        end

        attached = atom.atom_contacts.includes(contact: :linked_user).filter_map(&:contact)
        recent_voice = workspace_voice_contacts_for(atom, limit: max_samples)

        (attached + recent_voice).uniq(&:id).each do |contact|
          break if samples.length >= max_samples
          next if contact.nil? || contact.discarded?

          voice_clip = contact.resolved_voice_sample
          next if voice_clip.blank?

          label = contact.resolved_display_name.to_s.strip
          next if label.blank? || seen_labels.include?(label.downcase)

          pcm = SpeechService::VoiceSampleService.decode_to_pcm(voice_clip)
          next if pcm.blank?

          seen_labels << label.downcase
          samples << { label: label, pcm: pcm }
        end

        samples
      end

      def apply_solo_owner_identity(atom, segments)
        return segments unless atom.atom_contacts.kept.empty?

        unique_labels = segments.map { |seg| seg[:speaker].to_s.strip }.reject(&:blank?).uniq(&:downcase)
        return segments unless unique_labels.length == 1

        single_label = unique_labels.first
        return segments unless SpeechService::SpeakerNamer.placeholder?(single_label)

        owner_name = owner_display_name(atom.user)
        return segments if owner_name.blank?

        segments.map { |seg| seg.merge(speaker: owner_name) }
      end
    end
  end
end
