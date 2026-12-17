# frozen_string_literal: true

# app/services/atoms/follow_up_draft_service.rb
module Atoms
  # Drafts a ready-to-send follow-up email/message from a finished Atom's summary,
  # user scratchpad notes, and extracted action items.
  class FollowUpDraftService
    class << self
      def generate(user:, atom:, locale: nil)
        fallback = deterministic_fallback(atom)
        return fallback unless CreditsService.sufficient_credits?(user)

        language = summary_language_for(locale)
        prompt = format(AiConstants::AiPrompt::FOLLOW_UP_DRAFT, language: language)
        content = build_atom_context(atom)

        result = Ai::RunService.execute_prompt(
          user: user,
          feature: AiConstants::RunFeature::FOLLOW_UP_DRAFT,
          profile_key: AiConstants::SlashPresetKey::FOLLOW_UP,
          system_prompt: prompt,
          user_content: content,
          metadata: {
            AiConstants::RequestMetadata::ATOM_ID => atom.id,
            AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::FOLLOW_UP_DRAFT
          }
        )

        return fallback if result[:error].present?

        raw_text = Ai::Providers::Client.text_from(result).to_s.strip
        parsed = decode_toon_response(raw_text)
        return fallback unless parsed.is_a?(Hash)

        subject = normalize_punctuation(parsed["subject"].to_s.strip).presence || normalize_punctuation(fallback[:subject])
        body = normalize_punctuation(parsed["body"].to_s.gsub('\n', "\n").strip).presence || normalize_punctuation(fallback[:body])

        { subject: subject, body: body }
      rescue StandardError => e
        Rails.logger.warn("[FOLLOW-UP-DRAFT] AI generation fallback for atom #{atom.id}: #{e.message}")
        fallback
      end

      private

      def normalize_punctuation(text)
        text.to_s.gsub(/\s*[\u2014\u2013]\s*/, " - ").strip
      end

      def build_atom_context(atom)
        lines = [ "Meeting title: #{atom.title}" ]
        summary_text = extract_summary_text(atom)
        lines << "\nSummary:\n#{summary_text}" if summary_text.present?
        lines << "\nUser notes:\n#{atom.note}" if atom.note.present?

        reminders = active_reminders_for(atom)
        if reminders.any?
          lines << "\nAction items:"
          reminders.each do |reminder|
            state = reminder[AtomConstants::ReminderKey::COMPLETED] == true ? "done" : "open"
            lines << "- [#{state}] #{reminder[AtomConstants::ReminderKey::TITLE]}"
          end
        end

        lines.join("\n")
      end

      def deterministic_fallback(atom)
        summary_text = extract_summary_text(atom).presence || atom.note.to_s.strip
        reminders = active_reminders_for(atom).reject { |item| item[AtomConstants::ReminderKey::COMPLETED] == true }

        parts = [ "Hi team,", "", "Thanks for taking the time for \"#{atom.title}\"." ]
        if summary_text.present?
          parts << ""
          parts << "Summary:"
          parts << summary_text.truncate(800)
        end
        if reminders.any?
          parts << ""
          parts << "Next steps:"
          reminders.each { |item| parts << "- #{item[AtomConstants::ReminderKey::TITLE]}" }
        end
        parts << ""
        parts << "Best,"

        {
          subject: "Follow-up: #{atom.title}",
          body: parts.join("\n")
        }
      end

      def active_reminders_for(atom)
        Array(atom.metadata&.reminders).select do |item|
          item.is_a?(Hash) && Atom::Metadata.reminder_status_for(item) != AtomConstants::ReminderStatus::DISMISSED
        end
      end

      def extract_summary_text(atom)
        Array(atom.summary_blocks)
          .map { |block| block.is_a?(Hash) ? block["text"] : block.to_s }
          .compact_blank
          .join("\n\n")
      end

      def decode_toon_response(raw_text)
        inner = raw_text.match(/```toon\s*\n(.*?)\n```/mi)&.captures&.first || raw_text
        Ai::ToonService.decode(inner)
      rescue StandardError
        nil
      end

      def summary_language_for(locale)
        code = (locale.presence || I18n.locale).to_s.downcase.split(/[-_,;\s]/).first
        code == "my" ? "Burmese (Myanmar language)" : "English"
      end
    end
  end
end
