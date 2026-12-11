# frozen_string_literal: true

# app/services/atoms/recap_service.rb
module Atoms
  # Aggregates user activity metrics ("Your Week / Month / Year in Atoms")
  # directly from existing atom columns without extra AI calls.
  class RecapService
    VALID_PERIODS = %w[week month year].freeze
    STOP_TOPICS = %w[meeting notes summary general].freeze
    STOP_PEOPLE = %w[
      bro sis dude mate guys team everyone someone nobody user admin speaker
      host guest teacher student doctor client customer friend mom dad sir
      madam unknown me you we they person participant interviewer interviewee
      narrator assistant ai
    ].freeze
    NUMBERED_ROLE_PATTERN = /\A(?:bro|sis|guest|host|user|member|client|student|teacher|speaker|person|participant|unknown|voice)\s*#?\d+\z/i
    GENERATED_SPEAKER_PATTERN = /\A(?:#{SpeechConstants::Speaker::ADJECTIVES.join('|')})\s+(?:#{SpeechConstants::Speaker::ANIMALS.join('|')})(?:\s+\d+)?\z/i

    class << self
      def build(user:, period: "week", start_date: nil, end_date: nil)
        normalized_period = VALID_PERIODS.include?(period.to_s) ? period.to_s : "week"
        now = Time.current.utc
        range_start = parse_utc(start_date) || period_start(normalized_period, now)
        range_end = parse_utc(end_date) || now.end_of_day
        range_start, range_end = range_end, range_start if range_end < range_start

        atoms = user.atoms
                    .kept
                    .where("COALESCE(meeting_started_at, created_at) BETWEEN ? AND ?", range_start, range_end)
                    .select(:id, :source, :duration_secs, :meeting_started_at, :created_at, :keywords, :entities, :category_id, :transcript_segments)
                    .includes(:category, atom_contacts: { contact: :linked_user })
                    .to_a

        build_payload(
          period: normalized_period,
          range_start: range_start,
          range_end: range_end,
          atoms: atoms
        )
      end

      private

      def parse_utc(value)
        return nil if value.blank?

        text = value.to_s
        Time.iso8601(text).utc
      rescue ArgumentError
        begin
          Time.zone.parse(text)&.utc
        rescue ArgumentError
          nil
        end
      end

      def period_start(period, now)
        case period
        when "month"
          now.beginning_of_month
        when "year"
          now.beginning_of_year
        else
          now.beginning_of_week
        end
      end

      def build_payload(period:, range_start:, range_end:, atoms:)
        meetings = atoms.select { |atom| atom.source == AtomConstants::Source::MEETING }
        notes_count = atoms.count { |atom| atom.source == AtomConstants::Source::NOTE }
        total_seconds = atoms.sum { |atom| atom.duration_secs.to_i }
        total_minutes = (total_seconds / 60.0).round

        people_counts = count_terms(extract_meeting_people(meetings))
        org_counts = count_terms(atoms.flat_map { |atom| Array(atom.entities["organizations"]) })
        keyword_counts = count_terms(atoms.flat_map { |atom| Array(atom.keywords) }, ignore: STOP_TOPICS)

        {
          period: period,
          period_label: format_period_label(period, range_start, range_end),
          range_start: range_start.iso8601,
          range_end: range_end.iso8601,
          atoms_count: atoms.size,
          meetings_count: meetings.size,
          notes_count: notes_count,
          total_minutes: total_minutes,
          busiest_weekday: busiest_weekday_for(meetings.presence || atoms),
          unique_people_count: people_counts.size,
          top_people: top_entries(people_counts, limit: 5),
          top_organizations: top_entries(org_counts, limit: 5),
          top_keywords: top_entries(keyword_counts, limit: 6),
          top_neuron: resolve_top_neuron(atoms),
          persona_key: resolve_persona(
            atoms_count: atoms.size,
            meetings_count: meetings.size,
            notes_count: notes_count,
            total_minutes: total_minutes,
            unique_people_count: people_counts.size
          )
        }
      end

      def format_period_label(period, range_start, range_end)
        case period
        when "month"
          range_start.strftime("%B %Y")
        when "year"
          range_start.strftime("%Y")
        else
          "#{range_start.strftime('%b %-d')} - #{range_end.strftime('%b %-d')}"
        end
      end

      def extract_meeting_people(meetings)
        meetings.flat_map do |atom|
          verified = atom.atom_contacts.filter_map do |atom_contact|
            contact = atom_contact.contact
            next if contact.nil? || contact.discarded?

            contact.resolved_display_name.to_s.strip.presence
          end.uniq(&:downcase)
          next verified if verified.any?

          speaker_names = Array(atom.transcript_segments).filter_map do |segment|
            segment["speaker"] if segment.is_a?(Hash)
          end
          entity_names = Array(atom.entities["people"])

          (speaker_names + entity_names)
            .filter_map { |raw| normalize_person_name(raw) }
            .uniq(&:downcase)
        end
      end

      def normalize_person_name(raw)
        clean = raw.to_s.strip.gsub(/\s+/, " ")
        return nil if clean.length < 2
        return nil unless clean.match?(/\p{L}/)

        down = clean.downcase
        return nil if STOP_PEOPLE.include?(down)
        return nil if clean.match?(SpeechConstants::Speaker::GENERIC_PATTERN)
        return nil if clean.match?(NUMBERED_ROLE_PATTERN)
        return nil if clean.match?(GENERATED_SPEAKER_PATTERN)

        clean
      end

      def busiest_weekday_for(atoms)
        return nil if atoms.size < 2

        counts = Hash.new(0)
        atoms.each do |atom|
          timestamp = (atom.meeting_started_at || atom.created_at).utc
          counts[timestamp.strftime("%A")] += 1
        end
        counts.max_by { |_, count| count }&.first
      end

      def count_terms(values, ignore: [])
        buckets = {}
        values.each do |raw|
          clean = raw.to_s.strip
          next if clean.blank?

          key = clean.downcase
          next if ignore.include?(key)

          buckets[key] ||= { label: clean, count: 0 }
          buckets[key][:count] += 1
        end
        buckets.values
      end

      def top_entries(entries, limit:)
        entries
          .sort_by { |entry| [ -entry[:count], entry[:label].downcase ] }
          .first(limit)
          .map { |entry| { name: entry[:label], count: entry[:count] } }
      end

      def resolve_top_neuron(atoms)
        categorized = atoms.select { |atom| atom.category.present? }
        return nil if categorized.empty?

        category, grouped = categorized.group_by(&:category).max_by { |_, list| list.size }
        return nil unless category

        {
          id: category.id,
          name: category.name,
          atoms_count: grouped.size
        }
      end

      def resolve_persona(atoms_count:, meetings_count:, notes_count:, total_minutes:, unique_people_count:)
        return "fresh_start" if atoms_count.zero?
        return "connector" if unique_people_count >= 5
        return "deep_focus" if total_minutes >= 180
        return "spark_writer" if notes_count > meetings_count

        "steady_builder"
      end
    end
  end
end
