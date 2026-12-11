# frozen_string_literal: true

# app/services/atoms/auto_categorizer.rb
# Assigns an unassigned (or General) atom to the best-matching user Neuron
# (Category) using token overlap against Neuron names, descriptions, and
# existing atom keywords/titles. Skips silently when no custom Neuron has a
# confident match so users never get misfiled notes.
module Atoms
  class AutoCategorizer
    DEFAULT_BUCKET_NAME = "general".freeze
    MIN_TOKEN_LENGTH = 3
    MIN_CONFIDENCE_SCORE = 4

    class << self
      def assign!(atom)
        return nil if atom.blank? || atom.user.blank?
        return nil unless eligible_for_auto_assign?(atom)

        candidates = candidate_categories_for(atom.user)
        return nil if candidates.empty?

        atom_signal = signal_for_atom(atom)
        return nil if atom_signal[:full_text].blank?

        scored = candidates.filter_map do |category|
          score = score_category(category, atom_signal)
          next if score <= 0

          { category: category, score: score }
        end

        return nil if scored.empty?

        scored.sort_by! { |entry| -entry[:score] }
        best = scored.first
        runner_up = scored.second

        return nil if best[:score] < MIN_CONFIDENCE_SCORE
        return nil if runner_up && best[:score] == runner_up[:score]

        atom.update!(category_id: best[:category].id)
        best[:category]
      rescue StandardError => e
        Rails.logger.warn("[Atoms::AutoCategorizer] skipped for atom #{atom&.id}: #{e.message}")
        nil
      end

      private

      def eligible_for_auto_assign?(atom)
        return true if atom.category_id.blank?

        atom.category&.name.to_s.strip.downcase == DEFAULT_BUCKET_NAME
      end

      def candidate_categories_for(user)
        user.categories.kept.includes(:atoms).ordered.reject do |category|
          category.name.to_s.strip.downcase == DEFAULT_BUCKET_NAME
        end
      end

      def signal_for_atom(atom)
        summary_text = Array(atom.summary_blocks).filter_map do |block|
          block.is_a?(Hash) ? (block["text"] || block[:text] || block["content"] || block[:content]) : block.to_s
        end.join(" ")

        entity_terms = if atom.entities.is_a?(Hash)
          atom.entities.values.flatten.map(&:to_s)
        else
          []
        end

        headline_text = [
          atom.title.to_s,
          Array(atom.keywords).join(" "),
          entity_terms.join(" ")
        ].join(" ")

        full_text = [ headline_text, atom.note.to_s, summary_text ].join(" ").downcase

        {
          headline_down: headline_text.downcase,
          full_text: full_text,
          tokens: tokenize(full_text)
        }
      end

      def score_category(category, atom_signal)
        name_down = category.name.to_s.strip.downcase
        return 0 if name_down.blank?

        score = 0
        name_tokens = tokenize(name_down)

        # Direct Neuron name match in title/keywords/entities or body
        if name_down.length >= MIN_TOKEN_LENGTH
          score += 8 if atom_signal[:headline_down].include?(name_down)
          score += 5 if atom_signal[:full_text].include?(name_down)
        end

        name_overlap = (name_tokens & atom_signal[:tokens]).size
        score += name_overlap * 4

        context_text = [
          category.description.to_s,
          category.atoms.kept.limit(10).pluck(:title, :keywords).flatten.join(" ")
        ].join(" ").downcase

        context_tokens = tokenize(context_text) - name_tokens
        context_overlap = (context_tokens & atom_signal[:tokens]).size
        score += [ context_overlap, 4 ].min * 2

        score
      end

      def tokenize(text)
        text.to_s
            .downcase
            .scan(/[\p{L}\p{M}\p{N}]{#{MIN_TOKEN_LENGTH},}/)
            .uniq - AiConstants::Memory::STOPWORDS
      end
    end
  end
end
