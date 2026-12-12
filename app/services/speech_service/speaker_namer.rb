# frozen_string_literal: true

# app/services/speech_service/speaker_namer.rb
# Assigns friendly, memorable Adj + Animal speaker labels whenever a speaker's
# real name or nickname is not yet known (never boring "Speaker 1 / Speaker 2").
module SpeechService
  class SpeakerNamer
    class << self
      def for_index(one_based_index)
        idx = [ one_based_index.to_i, 1 ].max - 1
        adjectives = SpeechConstants::Speaker::ADJECTIVES
        animals = SpeechConstants::Speaker::ANIMALS
        total = adjectives.length * animals.length
        slot = idx % total
        adjective = adjectives[slot % adjectives.length]
        animal = animals[(slot + (slot / adjectives.length)) % animals.length]
        cycle = (idx / total) + 1
        base = "#{adjective} #{animal}"
        cycle == 1 ? base : "#{base} #{cycle}"
      end

      def generic?(label)
        clean = label.to_s.strip
        clean.empty? || clean.match?(SpeechConstants::Speaker::GENERIC_PATTERN)
      end

      def placeholder?(label)
        clean = label.to_s.strip
        return true if generic?(clean)

        clean.match?(placeholder_pattern)
      end

      def resolve(label, fallback_index: 1)
        clean = label.to_s.strip
        return for_index(fallback_index) if generic?(clean)

        clean
      end

      private

      def placeholder_pattern
        @placeholder_pattern ||= begin
          adjs = SpeechConstants::Speaker::ADJECTIVES.map { |w| Regexp.escape(w) }.join("|")
          animals = SpeechConstants::Speaker::ANIMALS.map { |w| Regexp.escape(w) }.join("|")
          /\A(?:#{adjs})\s+(?:#{animals})(?:\s+\d+)?\z/i
        end
      end
    end
  end
end
