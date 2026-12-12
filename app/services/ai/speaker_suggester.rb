# frozen_string_literal: true

# app/services/ai/speaker_suggester.rb
# Extracts real speaker names or clear speaker roles from an Atom's transcript
# using TOON output, billed through Ai::RunService, and caches the result with
# row locking on atom.metadata.suggested_speakers.
module Ai
  class SpeakerSuggester
    MAX_TRANSCRIPT_CHARS = 6_000
    MAX_SUGGESTIONS = 5
    MIN_LABEL_LENGTH = 2
    MAX_LABEL_LENGTH = 32

    class << self
      def suggest_for(atom, refresh: false)
        return [] if atom.nil?

        verified = verified_contact_names(atom)
        cached = atom.metadata.suggested_speakers
        return merge_suggestions(verified, cached) if cached.is_a?(Array) && !refresh

        transcript_text = extract_transcript_text(atom)
        return verified.first(MAX_SUGGESTIONS) if transcript_text.blank?
        return verified.first(MAX_SUGGESTIONS) unless CreditsService.sufficient_credits?(atom.user)

        result = Ai::RunService.execute_prompt(
          user: atom.user,
          feature: AiConstants::RunFeature::ANALYZE,
          profile_key: AiConstants::ProfileKey::ANALYZE,
          system_prompt: AiConstants::AiPrompt::SPEAKER_SUGGESTIONS.strip,
          user_content: "Title: #{atom.title}\n\nTranscript:\n#{transcript_text}",
          metadata: {
            AiConstants::RequestMetadata::ATOM_ID => atom.id,
            AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::SPEAKER_SUGGESTIONS
          }
        )
        return verified.first(MAX_SUGGESTIONS) if result[:error].present?

        suggestions = merge_suggestions(verified, parse_suggestions(Ai::Providers::Client.text_from(result)))
        atom.reload.with_lock do
          atom.metadata.suggested_speakers = suggestions
          atom.update!(metadata: atom.metadata)
        end
        suggestions
      end

      private

      def verified_contact_names(atom)
        atom.atom_contacts.includes(contact: :linked_user).filter_map do |atom_contact|
          contact = atom_contact.contact
          next if contact.nil? || contact.discarded?

          name = contact.resolved_display_name.to_s.strip
          valid_label?(name) ? name : nil
        end.uniq(&:downcase)
      end

      def merge_suggestions(verified, suggestions)
        (Array(verified) + Array(suggestions))
          .map { |entry| entry.to_s.strip }
          .reject(&:blank?)
          .uniq(&:downcase)
          .first(MAX_SUGGESTIONS)
      end

      def extract_transcript_text(atom)
        Array(atom.transcript_segments).filter_map do |segment|
          segment.is_a?(Hash) ? (segment["text"] || segment["content"]).to_s.strip : segment.to_s.strip
        end.reject(&:blank?).join("\n").truncate(MAX_TRANSCRIPT_CHARS)
      end

      def parse_suggestions(raw_output)
        raw = raw_output.to_s.strip
        return [] if raw.blank?

        toon_match = raw.match(/```toon\s*\n(.*?)\n```/mi)
        decoded = Ai::ToonService.decode(toon_match ? toon_match[1] : raw)
        list = decoded.is_a?(Hash) ? decoded["suggestions"] : decoded
        return [] unless list.is_a?(Array)

        list.map { |entry| entry.to_s.strip }
            .select { |label| valid_label?(label) }
            .uniq(&:downcase)
            .first(MAX_SUGGESTIONS)
      rescue StandardError
        []
      end

      def valid_label?(label)
        label.length.between?(MIN_LABEL_LENGTH, MAX_LABEL_LENGTH) &&
          !SpeechService::SpeakerNamer.generic?(label)
      end
    end
  end
end
