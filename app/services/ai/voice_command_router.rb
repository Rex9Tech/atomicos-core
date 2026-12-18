# frozen_string_literal: true

# app/services/ai/voice_command_router.rb
# Routes natural English/Burmese voice commands either to direct in-app
# navigation targets (start recording, spaces, reminders, contacts, search,
# specific meetings) or to Ask AtomicOS with the best-matching CEO AI profile.
module Ai
  class VoiceCommandRouter
    TRIGGER_PHRASE = /[\s,]*\b(?:atom(?:ic)?(?:\s+os)?\s+go)\b[.!?\s]*\z/i
    QUESTION_PREFIX = /\A(?:what|who|when|where|why|how|tell\s+me|summarize|summary|recap|brief|list|draft|explain)\b/i
    BURMESE_ASK_HINTS = /အနှစ်ချုပ်|ဘာ|ဘယ်|ဘယ်သူ|ဘယ်တော့|ပြောပြ|ရှင်းပြ|ဆုံးဖြတ်ချက်|လုပ်ဆောင်ရန်|နောက်ဆက်တွဲ|အန္တရာယ်|ပြင်ဆင်|မေး|သိချင်/

    START_RECORDING_PATTERNS = [
      /\A(?:please\s+)?(?:start|begin|new|open|launch)\s+(?:a\s+|an\s+|new\s+)?(?:live\s+)?(?:meeting\s+|voice\s+)?recording\b/i,
      /\A(?:please\s+)?(?:record|start)\s+(?:a\s+|new\s+)?meeting\b/i,
      /\A(?:(?:recording|meeting)\s*(?:စတင်|ဖွင့်)(?:ပါ|မယ်)?|အသံသွင်း(?:\s*(?:စတင်|ဖွင့်))?(?:ပါ|မယ်)?|အစည်းအဝေး\s*(?:စတင်|အသံသွင်း)(?:ပါ|မယ်)?)\z/i
    ].freeze

    OPEN_REMINDERS_PATTERNS = [
      /\A(?:please\s+)?(?:open|show|check|go\s+to|view)\s+(?:my\s+)?(?:reminders?|agenda|calendar|schedule|tasks?)\b/i,
      /\A(?:reminders?|agenda|calendar|schedule|tasks?|သတိပေးချက်(?:များ|တွေ)?|အစီအစဉ်(?:များ|တွေ)?)(?:\s*(?:တွေ|များ)?\s*(?:ဖွင့်|ပြ|ကြည့်|သွား)(?:ပေး)?(?:ပါ|မယ်)?)?\z/i
    ].freeze

    OPEN_CONTACTS_PATTERNS = [
      /\A(?:please\s+)?(?:open|show|go\s+to|view)\s+(?:my\s+)?(?:contacts?|people|directory)\b/i,
      /\A(?:contacts?|people|ဆက်သွယ်ရန်(?:များ|စာရင်း)?)(?:\s*(?:တွေ|များ)?\s*(?:ဖွင့်|ပြ|ကြည့်|သွား)(?:ပေး)?(?:ပါ|မယ်)?)?\z/i
    ].freeze

    OPEN_SEARCH_PATTERNS = [
      /\A(?:please\s+)?(?:open|go\s+to|show)\s+search\b/i,
      /\A(?:search|ရှာဖွေ(?:ရန်|မည်)?)(?:\s*(?:ဖွင့်|ပြ|သွား)(?:ပေး)?(?:ပါ|မယ်)?)?\z/i
    ].freeze

    NAVIGATION_VERB_PREFIX = /\A(?:please\s+)?(?:open|go\s+to|show(?:\s+me)?|switch\s+to|take\s+me\s+to)\s+(.+)\z/i
    BURMESE_NAVIGATION_SUFFIX = /\A(.+?)\s*(?:ကို|သို့)?\s*(?:ဖွင့်|ပြ|ကြည့်|သွား)(?:ပေး)?(?:ပါ|မယ်)?\z/i

    PROFILE_RULES = [
      [
        AiConstants::SlashPresetKey::FOLLOW_UP,
        [ /\bfollow[\s-]?ups?\b/i, /\bdraft\s+(?:an?\s+)?(?:email|message|reply)\b/i, /နောက်ဆက်တွဲ/ ]
      ],
      [
        AiConstants::SlashPresetKey::DECISIONS,
        [ /\bdecisions?\b/i, /\bwhat\s+did\s+we\s+(?:decide|agree|approve)\b/i, /ဆုံးဖြတ်ချက်/ ]
      ],
      [
        AiConstants::SlashPresetKey::ACTION_PLAN,
        [ /\baction\s+(?:plan|items?)\b/i, /\bnext\s+steps?\b/i, /\bto[\s-]?do\b/i, /\btasks?\b/i, /လုပ်ဆောင်ရန်/ ]
      ],
      [
        AiConstants::SlashPresetKey::BOARD_UPDATE,
        [ /\bboard\s+update\b/i, /\binvestor\s+update\b/i, /\bshareholders?\b/i ]
      ],
      [
        AiConstants::SlashPresetKey::RISK_AUDIT,
        [ /\brisks?\b/i, /\bblockers?\b/i, /\bbottlenecks?\b/i, /\bwhat\s+could\s+go\s+wrong\b/i, /\bassumptions?\b/i, /အန္တရာယ်/ ]
      ],
      [
        AiConstants::SlashPresetKey::CLIENT_RECAP,
        [ /\bclient\s+recap\b/i, /\bexternal\s+recap\b/i, /\b(?:share|send)\s+(?:to|with)\s+(?:the\s+)?client\b/i ]
      ],
      [
        AiConstants::SlashPresetKey::ONE_ON_ONE,
        [
          /\bprep(?:are)?\b/i,
          /\bgoing\s+(?:in)?to\b.*\bmeeting\b/i,
          /\bheading\s+into\b/i,
          /\bbefore\s+(?:my|the)\s+meeting\b/i,
          /\bkey\s+briefs?\b/i,
          /\bpast\s+related\s+meetings?\b/i,
          /\b1[:\s-]?on[:\s-]?1\b/i,
          /\b1:1\b/i,
          /\bcatch\s+up\s+with\b/i,
          /ပြင်ဆင်/
        ]
      ],
      [
        AiConstants::SlashPresetKey::EXEC_BRIEF,
        [
          /\bsummar(?:y|ize)\b/i,
          /\brecap\b/i,
          /\bbrief\s+me\b/i,
          /\bbriefing\b/i,
          /\btoday'?s\s+meetings?\b/i,
          /\bexecutive\s+brief\b/i,
          /\bwhat\s+did\s+i\s+miss\b/i,
          /\boverview\b/i,
          /အနှစ်ချုပ်/
        ]
      ]
    ].freeze

    class << self
      def strip_trigger(transcript)
        transcript.to_s.sub(TRIGGER_PHRASE, "").gsub(/\s+/, " ").strip
      end

      def route(user:, transcript:)
        clean = strip_trigger(transcript)
        return nil if clean.blank?

        unless question_or_ask_intent?(clean)
          if matches_any?(clean, START_RECORDING_PATTERNS)
            return command_payload(
              action: AiConstants::VoiceCommandAction::START_RECORDING,
              prompt: clean,
              route: "/live-activity",
              label: "Starting recording..."
            )
          end

          if matches_any?(clean, OPEN_REMINDERS_PATTERNS)
            return command_payload(
              action: AiConstants::VoiceCommandAction::OPEN_REMINDERS,
              prompt: clean,
              route: "/agenda?tab=reminders",
              label: "Opening reminders..."
            )
          end

          if matches_any?(clean, OPEN_CONTACTS_PATTERNS)
            return command_payload(
              action: AiConstants::VoiceCommandAction::OPEN_CONTACTS,
              prompt: clean,
              route: "/agenda?tab=people",
              label: "Opening contacts..."
            )
          end

          if matches_any?(clean, OPEN_SEARCH_PATTERNS)
            return command_payload(
              action: AiConstants::VoiceCommandAction::OPEN_SEARCH,
              prompt: clean,
              route: "/search",
              label: "Opening search..."
            )
          end

          if user.present? && (nav = resolve_navigation_target(user, clean))
            return nav
          end
        end

        command_payload(
          action: AiConstants::VoiceCommandAction::ASK,
          prompt: clean,
          profile_key: resolve_profile_key(clean)
        )
      end

      def resolve_profile_key(text)
        clean = text.to_s.strip
        return nil if clean.blank?

        candidate = PROFILE_RULES.each do |key, patterns|
          break key if matches_any?(clean, patterns)
        end
        return nil unless candidate.is_a?(String)
        return nil unless Ai::Profile.kept.where(key: candidate, enabled: true).exists?

        candidate
      rescue StandardError
        nil
      end

      private

      def question_or_ask_intent?(text)
        text.include?("?") || text.match?(QUESTION_PREFIX) || text.match?(BURMESE_ASK_HINTS)
      end

      def resolve_navigation_target(user, clean)
        return nil if question_or_ask_intent?(clean)

        match = clean.match(NAVIGATION_VERB_PREFIX) || clean.match(BURMESE_NAVIGATION_SUFFIX)
        return nil unless match

        target = match[1].to_s.strip
        return nil if target.blank?

        if (space = match_space(user, target))
          return command_payload(
            action: AiConstants::VoiceCommandAction::OPEN_SPACE,
            prompt: clean,
            route: "/molecule?molecule_id=#{space.id}",
            label: "Opening #{space.name}...",
            target_id: space.id
          )
        end

        if (atom = match_atom(user, target))
          return command_payload(
            action: AiConstants::VoiceCommandAction::OPEN_ATOM,
            prompt: clean,
            route: "/atom-detail?atom_id=#{atom.id}",
            label: "Opening #{atom.title}...",
            target_id: atom.id
          )
        end

        if (contact = match_contact(user, target))
          return command_payload(
            action: AiConstants::VoiceCommandAction::OPEN_CONTACT,
            prompt: clean,
            route: "/agenda?tab=people&contact_id=#{contact.id}",
            label: "Opening #{contact.resolved_display_name}...",
            target_id: contact.id
          )
        end

        nil
      end

      def match_space(user, raw_target)
        explicit_general = raw_target.match?(/\b(?:general|space|folder)\b/i)
        needle = raw_target.sub(/\A(?:my|the)\s+/i, "").sub(/\s+(?:space|folder)\z/i, "").strip.downcase
        return nil if needle.length < 2

        spaces = user.categories.kept.to_a
                     .reject { |cat| cat.general? && !explicit_general }
                     .sort_by { |cat| -cat.name.to_s.length }

        spaces.find do |cat|
          name = cat.name.to_s.strip.downcase
          name == needle || (name.length >= 2 && needle.include?(name)) || (needle.length >= 3 && name.include?(needle))
        end
      end

      def match_atom(user, raw_target)
        return nil unless raw_target.match?(/\b(?:meeting|note|recording|last|latest)\b/i)

        needle = raw_target
                 .sub(/\A(?:the|my)\s+/i, "")
                 .sub(/\A(?:last|latest)\s+/i, "")
                 .sub(/\s+(?:meeting|note|recording)\z/i, "")
                 .strip
        return nil if needle.length < 2

        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(needle)}%"
        user.atoms.kept.recent.where("title ILIKE ?", pattern).first
      end

      def match_contact(user, raw_target)
        needle = raw_target
                 .sub(/\A(?:my|the|contact)\s+/i, "")
                 .sub(/\s+(?:contact|profile)\z/i, "")
                 .strip
                 .downcase
        return nil if needle.length < 2

        contacts = user.contacts.kept.includes(:linked_user).to_a
                       .sort_by { |c| -c.resolved_display_name.to_s.length }

        contacts.find do |contact|
          display = contact.resolved_display_name.to_s.strip.downcase
          next false if display.length < 2

          display == needle || display.include?(needle) || needle.include?(display)
        end
      end

      def matches_any?(text, patterns)
        patterns.any? { |pattern| text.match?(pattern) }
      end

      def command_payload(action:, prompt:, profile_key: nil, route: nil, label: nil, target_id: nil)
        {
          action: action,
          prompt: prompt,
          profile_key: profile_key,
          route: route,
          label: label,
          target_id: target_id
        }
      end
    end
  end
end
