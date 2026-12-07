# frozen_string_literal: true

# app/services/ai/speaker_suggester.rb
# Extracts real speaker names or clear speaker roles from an Atom's transcript
# using TOON output and caches the result on atom.metadata.suggested_speakers.
module Ai
  class SpeakerSuggester
    MAX_TRANSCRIPT_CHARS = 6_000
    MAX_SUGGESTIONS = 5
    MIN_LABEL_LENGTH = 2
    MAX_LABEL_LENGTH = 32
    TEMPERATURE = 0.1
    MAX_TOKENS = 200

    class << self
      def suggest_for(atom, refresh: false)
        return [] if atom.nil?

        cached = atom.metadata.suggested_speakers
        return cached if cached.is_a?(Array) && !refresh

        transcript_text = extract_transcript_text(atom)
        return [] if transcript_text.blank?

        result = Ai::Providers::Client.chat(
          provider: AiConstants::Provider.default_provider,
          messages: [
            { role: AiConstants::ChatRole::SYSTEM, content: AiConstants::AiPrompt::SPEAKER_SUGGESTIONS.strip },
            { role: AiConstants::ChatRole::USER, content: "Title: #{atom.title}\n\nTranscript:\n#{transcript_text}" }
          ],
          temperature: TEMPERATURE,
          max_tokens: MAX_TOKENS
        )
        return [] if result[:error].present?

        suggestions = parse_suggestions(Ai::Providers::Client.text_from(result))
        atom.metadata.suggested_speakers = suggestions
        atom.update(metadata: atom.metadata)
        suggestions
      end

      private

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
