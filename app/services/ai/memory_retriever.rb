# frozen_string_literal: true

# app/services/ai/memory_retriever.rb
# Retrieves relevant past meetings and notes for Ask AtomicOS across all user
# neurons (with optional neuron scoping), date-range parsing, speaker/entity
# matching, and exact aggregate counts encoded strictly in TOON.
module Ai
  class MemoryRetriever
    MONTH_NAMES = {
      "january" => 1, "jan" => 1,
      "february" => 2, "feb" => 2,
      "march" => 3, "mar" => 3,
      "april" => 4, "apr" => 4,
      "may" => 5,
      "june" => 6, "jun" => 6,
      "july" => 7, "jul" => 7,
      "august" => 8, "aug" => 8,
      "september" => 9, "sept" => 9, "sep" => 9,
      "october" => 10, "oct" => 10,
      "november" => 11, "nov" => 11,
      "december" => 12, "dec" => 12
    }.freeze

    class << self
      # ContextPipeline provider interface
      def fetch(user:, query:, room: nil, atom_id: nil, timezone: nil)
        build_toon_context(user: user, query: query, room: room, atom_id: atom_id, timezone: timezone)
      end

      def build_toon_context(user:, query:, room: nil, atom_id: nil, timezone: nil)
        return nil if user.nil?

        zone = resolve_timezone(timezone)
        normalized_query = query.to_s.strip
        date_range = extract_date_range(normalized_query, timezone: zone)
        outcome = collect_records(
          user: user,
          query: normalized_query,
          room: room,
          atom_id: atom_id,
          date_range: date_range
        )
        records = outcome[:records]
        return nil if records.empty? && outcome[:total_workspace_atoms].zero?

        counts = {
          AiConstants::Memory::StatField::MATCHING => outcome[:total_matching_atoms],
          AiConstants::Memory::StatField::SHOWN => records.size,
          AiConstants::Memory::StatField::TOTAL => outcome[:total_workspace_atoms]
        }
        if date_range
          counts[AiConstants::Memory::StatField::DATE_RANGE] =
            "#{date_range.begin.to_date.strftime('%b %-d, %Y')} to #{date_range.end.to_date.strftime('%b %-d, %Y')}"
        end

        serialized = records.map { |atom| serialize_atom(atom, query: normalized_query, timezone: zone) }
        meetings = fit_within_budget(serialized)
        counts[AiConstants::Memory::StatField::SHOWN] = meetings.size

        payload = {
          AiConstants::Memory::PayloadKey::SCOPE => outcome[:scope_name],
          AiConstants::Memory::PayloadKey::COUNTS => counts,
          AiConstants::Memory::PayloadKey::RECORDS => meetings
        }

        toon = Ai::ToonService.encode(payload)
        "#{AiConstants::Memory::HEADER}\n```toon\n#{toon}\n```"
      rescue StandardError => e
        Rails.logger.warn("#{AiConstants::Memory::LOG_PREFIX} skipped: #{e.message}")
        nil
      end

      def extract_date_range(query, reference_time: Time.current, timezone: nil)
        text = query.to_s.downcase
        return nil if text.blank?

        zone_now = reference_time.in_time_zone(resolve_timezone(timezone))

        if text.match?(/\bday\s+after\s+tomorrow\b/) || text.include?("သန်ဘက်ခါ")
          day = zone_now + 2.days
          return day.beginning_of_day..day.end_of_day
        elsif text.match?(/\btomorrow\b/) || text.include?("မနက်ဖြန်")
          day = zone_now + 1.day
          return day.beginning_of_day..day.end_of_day
        elsif text.match?(/\byesterday\b/) || text.include?("မနေ့")
          day = zone_now - 1.day
          return day.beginning_of_day..day.end_of_day
        elsif text.match?(/\b(?:today|tonight|this\s+(?:evening|afternoon|morning))\b/) ||
            text.include?("ဒီနေ့") || text.include?("ယနေ့") ||
            text.include?("ဒီည") || text.include?("ယနေ့ည") ||
            text.include?("ဒီမနက်")
          return zone_now.beginning_of_day..zone_now.end_of_day
        elsif text.match?(/\bnext\s+week\b/) || text.include?("နောက်အပတ်") || text.include?("နောက်တစ်ပတ်")
          week = zone_now + 1.week
          return week.beginning_of_week..week.end_of_week
        elsif text.match?(/\bthis\s+week\b/) || text.include?("ဒီအပတ်") || text.include?("ယခုအပတ်")
          return zone_now.beginning_of_week..zone_now.end_of_week
        elsif text.match?(/\blast\s+week\b/) || text.include?("ပြီးခဲ့တဲ့အပတ်") || text.include?("အရင်အပတ်") || text.include?("လွန်ခဲ့တဲ့အပတ်")
          week = zone_now - 1.week
          return week.beginning_of_week..week.end_of_week
        elsif text.match?(/\bnext\s+month\b/) || text.include?("နောက်လ")
          month = zone_now.next_month
          return month.beginning_of_month..month.end_of_month
        elsif text.match?(/\bthis\s+month\b/) || text.include?("ဒီလ") || text.include?("ယခုလ")
          return zone_now.beginning_of_month..zone_now.end_of_month
        elsif text.match?(/\blast\s+month\b/) || text.include?("ပြီးခဲ့တဲ့လ") || text.include?("အရင်လ") || text.include?("လွန်ခဲ့တဲ့လ")
          month = zone_now.prev_month
          return month.beginning_of_month..month.end_of_month
        elsif (m = text.match(/\bnext\s+(\d{1,2})\s+(day|days|week|weeks|month|months)\b/))
          amount = m[1].to_i
          unit = m[2]
          return nil if amount <= 0

          end_at = case unit
          when "day", "days"
            (zone_now + amount.days).end_of_day
          when "week", "weeks"
            (zone_now + amount.weeks).end_of_day
          else
            (zone_now + amount.months).end_of_day
          end
          return zone_now..end_at
        elsif (m = text.match(/\b(?:last|past)\s+(\d{1,2})\s+(day|days|week|weeks|month|months)\b/))
          amount = m[1].to_i
          unit = m[2]
          return nil if amount <= 0

          start_at = case unit
          when "day", "days"
            (zone_now - [ amount - 1, 0 ].max.days).beginning_of_day
          when "week", "weeks"
            (zone_now - amount.weeks).beginning_of_day
          else
            (zone_now - amount.months).beginning_of_day
          end
          return start_at..zone_now.end_of_day
        end

        month_pattern = MONTH_NAMES.keys.join("|")
        if (m = text.match(/\b(?:in\s+)?(#{month_pattern})(?:\s+(20\d{2}))?\b/))
          month_num = MONTH_NAMES[m[1]]
          year = m[2]&.to_i || infer_month_year(month_num, zone_now)
          target = zone_now.change(year: year, month: month_num, day: 1)
          return target.beginning_of_month..target.end_of_month
        end

        nil
      end

      def extract_search_terms(query)
        downcased = query.to_s.downcase
        latin_terms = downcased.scan(/[a-z0-9][a-z0-9_-]{1,}/)
        myanmar_terms = downcased.scan(/\p{Myanmar}{2,}/)
        other_script_terms = downcased.scan(/[\p{L}\p{M}]{2,}/).reject do |term|
          term.match?(/\A[a-z0-9_-]+\z/) || term.match?(/\p{Myanmar}/)
        end
        raw_terms = (latin_terms + myanmar_terms + other_script_terms).uniq
        stopwords = AiConstants::Memory::STOPWORDS + AiConstants::Memory::BURMESE_STOPWORDS
        meaningful = (raw_terms - stopwords).reject do |term|
          MONTH_NAMES.key?(term) || term.match?(/\A\d+\z/)
        end
        meaningful.first(AiConstants::Memory::MAX_SEARCH_TERMS)
      end

      private

      def infer_month_year(month_num, zone_now)
        month_num > zone_now.month ? zone_now.year - 1 : zone_now.year
      end

      def collect_records(user:, query:, room:, atom_id:, date_range:)
        base_scope = user.atoms.kept.includes(:transcripts, :category, :assets, atom_contacts: { contact: :linked_user })
        total_workspace_atoms = user.atoms.kept.count
        room_category = room&.category
        preferred_category_id = (room_category.present? && room_category.kept? && !room_category.general?) ? room_category.id : nil
        scope_name = AiConstants::Memory::Scope::WORKSPACE

        pinned = nil
        if atom_id.present?
          pinned = base_scope.find_by(id: atom_id)
        end

        search_terms = extract_search_terms(query)
        candidates = run_filtered_query(
          base_scope,
          search_terms: search_terms,
          date_range: date_range,
          preferred_category_id: preferred_category_id
        )

        results = []
        seen_ids = {}
        max_results = AiConstants::Memory::MAX_RESULTS

        if pinned
          results << pinned
          seen_ids[pinned.id] = true
        end

        candidates[:records].each do |atom|
          next if seen_ids[atom.id]

          results << atom
          seen_ids[atom.id] = true
          break if results.size >= max_results
        end

        total_matching = candidates[:total_count]

        if pinned && !seen_ids.empty? && total_matching.zero? && date_range.nil? && search_terms.empty?
          total_matching = results.size
        end

        # If no specific filter matched at all and no date constraint was given,
        # attach recent workspace atoms so general greetings still have context.
        if results.size < max_results && date_range.nil? && search_terms.empty?
          base_scope.recent.limit(max_results).each do |atom|
            next if seen_ids[atom.id]

            results << atom
            seen_ids[atom.id] = true
            break if results.size >= max_results
          end
        end

        {
          records: results,
          total_matching_atoms: total_matching,
          total_workspace_atoms: total_workspace_atoms,
          scope_name: scope_name
        }
      end

      def run_filtered_query(scope, search_terms:, date_range:, preferred_category_id: nil)
        filtered = apply_date_range(scope, date_range)
        max_results = AiConstants::Memory::MAX_RESULTS

        if search_terms.empty?
          count = filtered.count
          records = filtered.order(Arel.sql("COALESCE(atoms.meeting_started_at, atoms.created_at) DESC"))
                            .limit(max_results)
                            .to_a
          return { records: records, total_count: count }
        end

        matched_ids = find_matching_ids(filtered, search_terms)
        if matched_ids.empty?
          # Cross-lingual MMI fallback: when a non-ASCII (e.g. Burmese) query or
          # explicit date filter matches zero exact tokens, still surface recent or
          # date-filtered atoms so the model can synthesize across languages.
          # Pure-English unmatched keyword queries without a date constraint
          # must return empty/zero rather than claiming unrelated meetings matched.
          cross_lingual_query = search_terms.any? { |term| !term.ascii_only? }
          return { records: [], total_count: 0 } unless cross_lingual_query || date_range.present?

          fallback_total = filtered.count
          return { records: [], total_count: 0 } if fallback_total.zero?

          loaded = filtered.order(Arel.sql("COALESCE(atoms.meeting_started_at, atoms.created_at) DESC"))
                           .limit(max_results * 2)
                           .to_a
          ranked = if preferred_category_id.present?
            loaded.sort_by do |atom|
              [
                atom.category_id == preferred_category_id ? 0 : 1,
                -(atom.meeting_started_at || atom.created_at).to_i
              ]
            end
          else
            loaded
          end
          return {
            records: ranked.first(max_results),
            total_count: date_range.present? ? fallback_total : 0
          }
        end

        loaded = filtered.where(id: matched_ids).to_a
        ranked = rank_atoms(loaded, search_terms, preferred_category_id: preferred_category_id)
        {
          records: ranked.first(max_results),
          total_count: matched_ids.size
        }
      end

      def apply_date_range(scope, date_range)
        return scope if date_range.nil?

        scope.where(
          "COALESCE(atoms.meeting_started_at, atoms.created_at) BETWEEN ? AND ?",
          date_range.begin.utc,
          date_range.end.utc
        )
      end

      def find_matching_ids(scope, terms)
        like_clauses = terms.map do |term|
          pattern = "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
          [
            "atoms.title ILIKE ? OR atoms.note ILIKE ? OR COALESCE(atoms.metadata->>'smart_notes', '') ILIKE ? OR atoms.summary_blocks::text ILIKE ? OR atoms.entities::text ILIKE ? OR atoms.transcript_segments::text ILIKE ? OR array_to_string(atoms.keywords, ' ') ILIKE ?",
            [ pattern, pattern, pattern, pattern, pattern, pattern, pattern ]
          ]
        end

        or_sql = like_clauses.map(&:first).join(" OR ")
        or_binds = like_clauses.flat_map(&:last)
        or_tsquery = terms.join(" | ")

        fts_ids = scope.where("atoms.search_vector @@ to_tsquery('simple', ?)", or_tsquery).pluck(:id)
        keyword_ids = scope.where("atoms.keywords && ARRAY[?]::varchar[]", terms).pluck(:id)
        ilike_ids = scope.where(or_sql, *or_binds).pluck(:id)

        transcript_likes = terms.map { "recording_transcripts.text ILIKE ?" }.join(" OR ")
        transcript_binds = terms.map { |term| "%#{ActiveRecord::Base.sanitize_sql_like(term)}%" }
        transcript_ids = scope.joins(:transcripts)
                              .where(transcript_likes, *transcript_binds)
                              .distinct
                              .pluck(:id)

        contact_likes = terms.map { "(contacts.display_name ILIKE ? OR contacts.email ILIKE ?)" }.join(" OR ")
        contact_binds = terms.flat_map do |term|
          pattern = "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
          [ pattern, pattern ]
        end
        contact_ids = scope.joins(atom_contacts: :contact)
                           .where(contact_likes, *contact_binds)
                           .distinct
                           .pluck(:id)

        linked_name_likes = terms.map { "users.name ILIKE ?" }.join(" OR ")
        linked_user_ids = User.kept.where(linked_name_likes, *terms.map { |term| "%#{ActiveRecord::Base.sanitize_sql_like(term)}%" }).select(:id)
        linked_contact_ids = scope.joins(atom_contacts: :contact)
                                  .where(contacts: { linked_user_id: linked_user_ids })
                                  .distinct
                                  .pluck(:id)

        asset_likes = terms.map do
          "(assets.extracted_text ILIKE ? OR assets.title ILIKE ? OR assets.name ILIKE ?)"
        end.join(" OR ")
        asset_binds = terms.flat_map do |term|
          pattern = "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
          [ pattern, pattern, pattern ]
        end
        asset_ids = scope.joins(:assets)
                         .where(assets: { discarded_at: nil })
                         .where(asset_likes, *asset_binds)
                         .distinct
                         .pluck(:id)

        (fts_ids + keyword_ids + ilike_ids + transcript_ids + contact_ids + linked_contact_ids + asset_ids).uniq
      end

      def rank_atoms(atoms, terms, preferred_category_id: nil)
        atoms.sort_by do |atom|
          score = relevance_score(atom, terms, preferred_category_id: preferred_category_id)
          timestamp = (atom.meeting_started_at || atom.created_at).to_i
          [ -score, -timestamp ]
        end
      end

      def relevance_score(atom, terms, preferred_category_id: nil)
        title_down = atom.title.to_s.downcase
        entities_down = atom.entities.to_s.downcase
        keywords_down = Array(atom.keywords).join(" ").downcase
        speakers_down = speaker_names_for(atom).join(" ").downcase
        participants_down = verified_contact_terms(atom).join(" ").downcase
        body_down = [
          atom.note.to_s,
          Array(atom.summary_blocks).map(&:to_s).join(" "),
          atom.transcripts.map(&:text).join(" "),
          atom.assets.filter_map { |asset| next if asset.discarded?; "#{asset.title} #{asset.extracted_text}" }.join(" ")
        ].join(" ").downcase

        score = 0
        terms.each do |term|
          term_matched = false
          if title_down.include?(term)
            score += 5
            term_matched = true
          end
          if participants_down.include?(term)
            score += 8
            term_matched = true
          end
          if entities_down.include?(term) || speakers_down.include?(term)
            score += 6
            term_matched = true
          end
          if keywords_down.include?(term)
            score += 4
            term_matched = true
          end
          if body_down.include?(term)
            score += 2
            term_matched = true
          end
          score += 3 if term_matched
        end
        score += 1 if preferred_category_id.present? && atom.category_id == preferred_category_id
        score
      end

      def serialize_atom(atom, query:, timezone: nil)
        summary = Array(atom.summary_blocks).filter_map do |block|
          block["text"].presence || block["content"].presence
        end.join("\n").strip
        excerpt = transcript_excerpt(atom, query)
        max_summary = AiConstants::Memory::MAX_SUMMARY_CHARS
        fields = AiConstants::Memory::AtomField
        speakers = speaker_names_for(atom)
        timestamp = (atom.meeting_started_at || atom.created_at)&.in_time_zone(resolve_timezone(timezone))
        space = atom.category if atom.category&.kept?
        space_link = (space && !space.general?) ? "/spaces/#{space.id}" : nil
        contact_links = atom.atom_contacts.filter_map do |atom_contact|
          contact = atom_contact.contact
          next if contact.nil? || contact.discarded?

          {
            "name" => contact.resolved_display_name,
            "link" => "/contacts/#{contact.id}"
          }
        end

        smart_notes = Array(atom.metadata.smart_notes)
                      .map { |entry| entry.to_s.strip }
                      .reject(&:blank?)
                      .join(" ; ")
                      .presence

        {
          fields::LINK               => "/atoms/#{atom.id}",
          fields::TITLE              => atom.title.to_s.gsub(/\s+/, " ").strip,
          fields::SOURCE             => atom.source,
          fields::SPACE              => space&.name,
          fields::SPACE_LINK         => space_link,
          fields::DATE               => timestamp&.strftime("%b %-d, %Y, %-I:%M %p"),
          fields::KEYWORDS           => Array(atom.keywords).join(", "),
          fields::ENTITIES           => atom.entities.presence,
          fields::CONTACTS           => contact_links.presence,
          fields::SPEAKERS           => speakers.join(", ").presence,
          fields::SMART_NOTES        => smart_notes,
          fields::NOTE               => atom.note.to_s.strip.truncate(max_summary),
          fields::SUMMARY            => summary.truncate(max_summary),
          fields::TRANSCRIPT_EXCERPT => excerpt,
          fields::ATTACHMENTS        => attachment_summaries_for(atom, query).presence
        }.compact_blank
      end

      def resolve_timezone(timezone)
        return timezone if timezone.is_a?(ActiveSupport::TimeZone)

        candidate = timezone.to_s.strip.presence || Current.timezone.to_s.strip.presence || "UTC"
        TimeService.resolve_zone(candidate)
      end

      def fit_within_budget(serialized_atoms)
        budget = AiConstants::Memory::MAX_TOTAL_CHARS
        selected = []
        used = 0

        serialized_atoms.each do |entry|
          entry_size = entry.to_s.length
          break if selected.any? && (used + entry_size > budget)

          selected << entry
          used += entry_size
        end

        selected
      end

      def verified_contact_terms(atom)
        atom.atom_contacts.filter_map do |atom_contact|
          contact = atom_contact.contact
          next if contact.nil? || contact.discarded?

          "#{contact.resolved_display_name} #{contact.email}"
        end
      end

      def speaker_names_for(atom)
        verified = atom.atom_contacts.filter_map do |atom_contact|
          contact = atom_contact.contact
          next if contact.nil? || contact.discarded?

          "#{contact.resolved_display_name} (#{contact.email})"
        end
        people = Array(atom.entities&.dig("people")).map(&:to_s).map(&:strip)
        transcript_speakers = Array(atom.transcript_segments).filter_map do |seg|
          name = seg["speaker"].to_s.strip
          next if name.blank? || name.match?(/\A(Speaker|Unknown)\s*\d*\z/i)

          name
        end

        (verified + people + transcript_speakers).reject(&:blank?).uniq.first(10)
      end

      def attachment_summaries_for(atom, query)
        search_terms = extract_search_terms(query)
        atom.assets.filter_map do |asset|
          next if asset.discarded?
          next if asset.type == AssetConstants::AssetType::THUMBNAIL || asset.type == AssetConstants::AssetType::SUBTITLE

          title = Asset.clean_title(
            asset.title.presence || asset.name,
            type: asset.type,
            format: asset.format,
            storage_key: asset.storage_key
          )
          text = asset.extracted_text.to_s.strip
          next if title.blank? && text.blank?

          snippet = if text.blank?
            nil
          elsif search_terms.any?
            matched_line = text.lines.find do |line|
              down = line.downcase
              search_terms.any? { |term| down.include?(term) }
            end
            (matched_line.presence || text).strip.truncate(AiConstants::Memory::MAX_SUMMARY_CHARS)
          else
            text.truncate(AiConstants::Memory::MAX_SUMMARY_CHARS)
          end

          {
            "name" => title,
            "format" => asset.format,
            "content" => snippet
          }.compact_blank
        end
      end

      def transcript_excerpt(atom, query)
        max_chars = AiConstants::Memory::MAX_TRANSCRIPT_EXCERPT_CHARS
        term = extract_search_terms(query).first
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
