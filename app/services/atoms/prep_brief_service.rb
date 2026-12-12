# frozen_string_literal: true

# app/services/atoms/prep_brief_service.rb
module Atoms
  # Synthesizes a 30-second pre-meeting prep brief from prior related notes
  # matching an upcoming meeting title or invited participant names/emails.
  class PrepBriefService
    FILLER_WORDS = %w[
      sync call meeting weekly daily monthly check review catchup
      discussion session with the and for from into about
    ].freeze

    class << self
      def generate(user:, title:, contacts: [], start_at: nil, locale: nil)
        clean_title = title.to_s.strip
        clean_contacts = Array(contacts).map { |name| name.to_s.strip }.reject(&:blank?)
        tokens = extract_tokens(clean_title, clean_contacts)
        matches = find_matching_atoms(user: user, tokens: tokens)
        open_actions = extract_open_actions(matches)

        if matches.empty?
          return {
            title: clean_title,
            has_history: false,
            summary: nil,
            bullets: [],
            open_actions: [],
            related_atoms: []
          }
        end

        synthesized = synthesize_with_ai(
          user: user,
          title: clean_title,
          contacts: clean_contacts,
          start_at: start_at,
          matches: matches,
          open_actions: open_actions,
          locale: locale
        )

        {
          title: clean_title,
          has_history: true,
          summary: synthesized[:summary],
          bullets: synthesized[:bullets],
          open_actions: open_actions.first(5),
          related_atoms: matches.map { |atom| serialize_related_atom(atom) }
        }
      end

      private

      def extract_tokens(title, contacts)
        raw = ([ title ] + contacts).join(" ").downcase
        raw.scan(/[\p{L}\p{N}\p{M}]+/)
           .select { |word| word.length >= 3 && !FILLER_WORDS.include?(word) }
           .uniq
      end

      def find_matching_atoms(user:, tokens:)
        return [] if tokens.empty?

        query_text = tokens.first(6).join(" ")
        title_patterns = tokens.first(5).map { |token| "%#{ActiveRecord::Base.sanitize_sql_like(token)}%" }
        base = user.atoms.kept.includes(atom_contacts: { contact: :linked_user })

        fts_matches = base
                        .where("search_vector @@ plainto_tsquery('simple', ?) OR title ILIKE ANY (ARRAY[?])", query_text, title_patterns)
                        .recent
                        .limit(30)
                        .to_a

        contact_likes = tokens.first(5).map { "(contacts.display_name ILIKE ? OR contacts.email ILIKE ?)" }.join(" OR ")
        contact_binds = tokens.first(5).flat_map do |token|
          pattern = "%#{ActiveRecord::Base.sanitize_sql_like(token)}%"
          [ pattern, pattern ]
        end
        contact_atom_ids = user.atoms
                               .kept
                               .joins(atom_contacts: :contact)
                               .where(contact_likes, *contact_binds)
                               .distinct
                               .limit(30)
                               .pluck(:id)
        contact_matches = contact_atom_ids.any? ? base.where(id: contact_atom_ids).to_a : []

        recent_fallback = base.recent.limit(60).to_a
        candidates = (contact_matches + fts_matches + recent_fallback).uniq(&:id)
        scored = candidates.filter_map do |atom|
          score = score_atom(atom, tokens)
          next if score.zero?

          [ atom, score ]
        end

        scored
          .sort_by { |atom, score| [ -score, -atom.created_at.to_i ] }
          .first(5)
          .map(&:first)
      end

      def score_atom(atom, tokens)
        contact_text = atom.atom_contacts.filter_map do |atom_contact|
          contact = atom_contact.contact
          next if contact.nil? || contact.discarded?

          "#{contact.resolved_display_name} #{contact.email}"
        end.join(" ").downcase

        haystack = [
          atom.title,
          Array(atom.keywords).join(" "),
          Array(atom.entities["people"]).join(" "),
          Array(atom.entities["organizations"]).join(" "),
          Array(atom.summary_blocks).map { |block| block.is_a?(Hash) ? block["text"] : block.to_s }.join(" ")
        ].join(" ").downcase

        title_text = atom.title.to_s.downcase
        tokens.sum do |token|
          score = 0
          score += 4 if contact_text.include?(token)
          if title_text.include?(token)
            score + 3
          elsif haystack.include?(token)
            score + 1
          else
            score
          end
        end
      end

      def extract_open_actions(atoms)
        atoms.flat_map do |atom|
          reminders = atom.metadata&.reminders
          next [] unless reminders.is_a?(Array)

          reminders.each_with_index.filter_map do |reminder, idx|
            next unless reminder.is_a?(Hash)
            next if Atom::Metadata.reminder_status_for(reminder) == AtomConstants::ReminderStatus::DISMISSED
            next if reminder[AtomConstants::ReminderKey::COMPLETED] == true

            title = reminder[AtomConstants::ReminderKey::TITLE].to_s.strip
            next if title.blank?

            {
              atom_id: atom.id,
              atom_title: atom.title,
              reminder_id: Atom::Metadata.reminder_id_for(reminder, idx),
              title: title,
              due_at: reminder[AtomConstants::ReminderKey::DUE_AT]
            }
          end
        end
      end

      def synthesize_with_ai(user:, title:, contacts:, start_at:, matches:, open_actions:, locale:)
        fallback = deterministic_fallback(matches: matches, open_actions: open_actions)
        return fallback unless CreditsService.sufficient_credits?(user)

        language = summary_language_for(locale)
        prompt = format(AiConstants::AiPrompt::PREP_BRIEF, language: language)
        context = build_context_text(title: title, contacts: contacts, start_at: start_at, matches: matches, open_actions: open_actions)

        result = Ai::RunService.execute_prompt(
          user: user,
          feature: AiConstants::RunFeature::PREP_BRIEF,
          profile_key: AiConstants::SlashPresetKey::EXEC_BRIEF,
          system_prompt: prompt,
          user_content: context,
          metadata: {
            AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::PREP_BRIEF,
            match_count: matches.size
          }
        )

        return fallback if result[:error].present?

        raw_text = Ai::Providers::Client.text_from(result).to_s.strip
        parsed = decode_toon_response(raw_text)
        return fallback unless parsed.is_a?(Hash)

        summary = strip_markdown(parsed["summary"].to_s).presence || fallback[:summary]
        bullets = Array(parsed["bullets"]).map do |item|
          strip_markdown(item.is_a?(Hash) ? item.values.first.to_s : item.to_s)
        end.reject(&:blank?).first(3)
        bullets = fallback[:bullets] if bullets.empty?

        { summary: summary, bullets: bullets }
      rescue StandardError => e
        Rails.logger.warn("[PREP-BRIEF] AI synthesis fallback: #{e.message}")
        fallback
      end

      def build_context_text(title:, contacts:, start_at:, matches:, open_actions:)
        lines = [ "Upcoming meeting: #{title}" ]
        lines << "Start: #{start_at}" if start_at.present?
        lines << "Participants: #{contacts.join(', ')}" if contacts.any?
        lines << ""
        lines << "Related past notes:"

        matches.each do |atom|
          raw_summary = Array(atom.summary_blocks).map { |b| b.is_a?(Hash) ? b["text"] : b.to_s }.join(" ")
          summary_text = strip_markdown(raw_summary).truncate(600, separator: /\s/)
          lines << "- #{atom.title} (#{atom.created_at.strftime('%Y-%m-%d')}): #{summary_text}"
        end

        if open_actions.any?
          lines << ""
          lines << "Open action items from past meetings:"
          open_actions.first(6).each { |item| lines << "- #{item[:title]} (from #{item[:atom_title]})" }
        end

        lines.join("\n")
      end

      def deterministic_fallback(matches:, open_actions:)
        latest = matches.first
        bullets = matches.first(3).map do |atom|
          raw_summary = Array(atom.summary_blocks)
                        .map { |block| block.is_a?(Hash) ? block["text"] : block.to_s }
                        .join(" ")
          clean_title = atom.title.to_s.strip
          cleaned_summary = strip_markdown(raw_summary)
                            .sub(/\A#{Regexp.escape(clean_title)}\s*[:\-]?\s*/i, "")
                            .strip
          summary_line = extract_brief_snippet(cleaned_summary, max_chars: 320)
          summary_line.present? ? "#{clean_title}: #{summary_line}" : clean_title
        end

        summary = if open_actions.any?
          "Found #{matches.size} related note(s) and #{open_actions.size} open action item(s), most recently \"#{latest.title}\"."
        else
          "Found #{matches.size} related note(s), most recently \"#{latest.title}\"."
        end

        { summary: summary, bullets: bullets }
      end

      def extract_brief_snippet(text, max_chars: 320)
        clean = text.to_s.squish
        return "" if clean.blank?
        return clean if clean.length <= max_chars

        sentences = clean.split(/(?<=[.!?])\s+/)
        collected = +""
        sentences.each do |sentence|
          candidate = collected.empty? ? sentence : "#{collected} #{sentence}"
          break if candidate.length > max_chars && !collected.empty?

          collected = candidate
        end

        return collected if collected.present? && collected.length <= max_chars

        clean.truncate(max_chars, separator: /\s/, omission: "...")
      end

      def strip_markdown(text)
        clean = text.to_s.dup
        clean.gsub!(/\[([^\]]+)\]\([^)]+\)/, '\1')
        clean.gsub!(/(?:\*\*|__|\*|`|#+\s*)/, "")
        clean.gsub!(/(?:^|\s)[•]\s+/, " ")
        clean.squish
      end

      def serialize_related_atom(atom)
        {
          id: atom.id,
          title: atom.title,
          source: atom.source,
          date: (atom.meeting_started_at || atom.created_at).iso8601
        }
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
