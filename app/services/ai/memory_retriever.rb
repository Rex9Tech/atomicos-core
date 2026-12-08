# frozen_string_literal: true

# app/services/ai/memory_retriever.rb
# Retrieves relevant past meetings & notes for Ask Atomic using PostgreSQL
# full-text search (search_vector), keyword/entity GIN indexes, and
# recording_transcripts fallback, then encodes the memory bundle strictly in TOON.
module Ai
  class MemoryRetriever
    class << self
      def build_toon_context(user:, query:, room: nil, atom_id: nil)
        return nil if user.nil?

        records = collect_records(user: user, query: query.to_s.strip, room: room, atom_id: atom_id)
        return nil if records.empty?

        scope_name = if room&.category_id.present?
          AiConstants::Memory::Scope::NEURON
        else
          AiConstants::Memory::Scope::WORKSPACE
        end

        payload = {
          AiConstants::Memory::PayloadKey::MEMORY_SCOPE => scope_name,
          AiConstants::Memory::PayloadKey::MEETINGS     => records.map { |atom| serialize_atom(atom, query: query.to_s.strip) }
        }

        toon = Ai::ToonService.encode(payload)
        "#{AiConstants::Memory::HEADER}\n```toon\n#{toon}\n```"
      rescue StandardError => e
        Rails.logger.warn("#{AiConstants::Memory::LOG_PREFIX} skipped: #{e.message}")
        nil
      end

      private

      def collect_records(user:, query:, room:, atom_id:)
        results = []
        seen_ids = {}
        max_results = AiConstants::Memory::MAX_RESULTS

        if atom_id.present?
          pinned = user.atoms.kept.includes(:transcripts).find_by(id: atom_id)
          if pinned
            results << pinned
            seen_ids[pinned.id] = true
          end
        end

        scope = user.atoms.kept.includes(:transcripts)
        scope = scope.in_category(room.category_id) if room&.category_id.present?

        if query.present?
          matched = search_atoms(scope, query)
          matched.each do |atom|
            next if seen_ids[atom.id]

            results << atom
            seen_ids[atom.id] = true
            break if results.size >= max_results
          end
        end

        if results.size < max_results
          scope.recent.limit(max_results - results.size).each do |atom|
            next if seen_ids[atom.id]

            results << atom
            seen_ids[atom.id] = true
          end
        end

        results
      end

      def search_atoms(scope, query)
        max_results = AiConstants::Memory::MAX_RESULTS
        raw_terms = query.downcase.scan(/[\p{L}\p{N}\p{M}]{2,}/).uniq
        sanitized_terms = (raw_terms - AiConstants::Memory::STOPWORDS).presence || raw_terms
        sanitized_terms = sanitized_terms.first(AiConstants::Memory::MAX_SEARCH_TERMS)
        return scope.recent.limit(max_results) if sanitized_terms.empty?

        like_clauses = sanitized_terms.map do |term|
          pattern = "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
          [
            "atoms.title ILIKE ? OR atoms.note ILIKE ? OR atoms.summary_blocks::text ILIKE ? OR atoms.entities::text ILIKE ? OR array_to_string(atoms.keywords, ' ') ILIKE ?",
            [ pattern, pattern, pattern, pattern, pattern ]
          ]
        end

        or_sql = like_clauses.map(&:first).join(" OR ")
        or_binds = like_clauses.flat_map(&:last)

        or_tsquery = sanitized_terms.join(" | ")
        fts_atoms = scope.where("atoms.search_vector @@ to_tsquery('simple', ?)", or_tsquery)
                         .recent
                         .limit(max_results)
                         .to_a
        return fts_atoms if fts_atoms.size >= max_results

        keyword_atoms = scope.where("atoms.keywords && ARRAY[?]::varchar[]", sanitized_terms)
                             .recent
                             .limit(max_results)
                             .to_a

        ilike_atoms = scope.where(or_sql, *or_binds)
                           .recent
                           .limit(max_results)
                           .to_a

        transcript_likes = sanitized_terms.map { "recording_transcripts.text ILIKE ?" }.join(" OR ")
        transcript_binds = sanitized_terms.map { |term| "%#{ActiveRecord::Base.sanitize_sql_like(term)}%" }
        transcript_atoms = scope.joins(:transcripts)
                                .where(transcript_likes, *transcript_binds)
                                .distinct
                                .recent
                                .limit(max_results)
                                .to_a

        (fts_atoms + keyword_atoms + ilike_atoms + transcript_atoms).uniq(&:id).first(max_results)
      end

      def serialize_atom(atom, query:)
        summary = Array(atom.summary_blocks).filter_map do |block|
          block["text"].presence || block["content"].presence
        end.join("\n").strip
        excerpt = transcript_excerpt(atom, query)
        max_summary = AiConstants::Memory::MAX_SUMMARY_CHARS
        fields = AiConstants::Memory::AtomField

        {
          fields::ID                 => atom.id,
          fields::TITLE              => atom.title,
          fields::SOURCE             => atom.source,
          fields::DATE               => (atom.meeting_started_at || atom.created_at)&.utc&.iso8601,
          fields::KEYWORDS           => Array(atom.keywords).join(", "),
          fields::ENTITIES           => atom.entities.presence,
          fields::NOTE               => atom.note.to_s.strip.truncate(max_summary),
          fields::SUMMARY            => summary.truncate(max_summary),
          fields::TRANSCRIPT_EXCERPT => excerpt
        }.compact_blank
      end

      def transcript_excerpt(atom, query)
        max_chars = AiConstants::Memory::MAX_TRANSCRIPT_EXCERPT_CHARS
        term = query.downcase.scan(/[\p{L}\p{N}\p{M}]{3,}/).first
        if term.present? && atom.transcripts.any?
          row = atom.transcripts.sort_by(&:sequence_index).find { |slice| slice.text.to_s.downcase.include?(term) }
          return row.text.to_s.strip.truncate(max_chars) if row
        end

        Array(atom.transcript_segments).first(AiConstants::Memory::MAX_FALLBACK_SEGMENTS).filter_map do |seg|
          text = seg["text"].to_s.strip
          next if text.empty?

          speaker = SpeechService::SpeakerNamer.resolve(seg["speaker"], fallback_index: 1)
          "#{speaker}: #{text}"
        end.join(" | ").truncate(max_chars)
      end
    end
  end
end
