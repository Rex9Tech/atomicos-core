# frozen_string_literal: true

# app/services/ai/calendar_retriever.rb
# Builds a request-scoped TOON calendar and reminder context for Ask AtomicOS.
# Reads live 180-day device calendar snapshots sent on the chat request without
# persisting calendar events to Postgres, combining them with active AtomicOS reminders.
module Ai
  class CalendarRetriever
    class << self
      # Normalizes an incoming device calendar snapshot into strictly JSON-primitive
      # structures safe for ActiveJob arguments (zero Time/Date/Symbol values).
      def normalize_snapshot(raw)
        return nil unless raw.respond_to?(:to_h)

        hash = raw.to_h.stringify_keys
        return nil unless hash.key?("connected")

        connected = ActiveModel::Type::Boolean.new.cast(hash["connected"]) == true
        return { "connected" => false } unless connected

        horizon_days = hash["horizon_days"].to_i
        horizon_days = AiConstants::Calendar::LOOKAHEAD_DAYS if horizon_days <= 0

        {
          "connected" => true,
          "horizon_days" => horizon_days,
          "window_start" => TimeService.iso8601(hash["window_start"]),
          "window_end" => TimeService.iso8601(hash["window_end"]),
          "events" => deduplicate_snapshot_events(hash["events"]).first(AiConstants::Calendar::MAX_SNAPSHOT_EVENTS)
        }.compact
      end

      def fetch(user:, query:, room: nil, atom_id: nil, timezone: nil, calendar_snapshot: nil)
        return nil if user.nil?

        snapshot = normalize_snapshot(calendar_snapshot)
        calendar_status = resolve_calendar_status(snapshot)
        zone = TimeService.resolve_zone(timezone)
        zone_now = Time.current.in_time_zone(zone)

        horizon_days = snapshot&.dig("horizon_days") || AiConstants::Calendar::LOOKAHEAD_DAYS
        horizon_start = TimeService.parse_utc(snapshot&.dig("window_start"))&.in_time_zone(zone) || zone_now.beginning_of_day
        horizon_end = TimeService.parse_utc(snapshot&.dig("window_end"))&.in_time_zone(zone) || (zone_now + horizon_days.days).end_of_day

        selection = select_schedule_items(
          user: user,
          snapshot: snapshot,
          calendar_status: calendar_status,
          query: query,
          zone: zone,
          zone_now: zone_now,
          horizon_days: horizon_days,
          horizon_start: horizon_start,
          horizon_end: horizon_end
        )
        combined = selection[:items]
        return nil if calendar_status == "not_available" && combined.empty?

        shown = combined.first(AiConstants::Calendar::MAX_EVENTS)
        counts = {
          "upcoming_count" => combined.count { |item| item["status"] == "upcoming" },
          "in_progress_count" => combined.count { |item| item["status"] == "in_progress" },
          "completed_count" => combined.count { |item| item["status"] == "completed" },
          "total_in_window" => combined.size
        }

        payload = {
          "calendar_status" => calendar_status,
          "calendar_horizon" => calendar_status == "connected" ? "#{format_day(horizon_start, zone)} to #{format_day(horizon_end, zone)} (next #{horizon_days} days)" : nil,
          "checked_window" => selection[:checked_window],
          "beyond_horizon" => selection[:beyond_horizon] ? true : nil,
          "counts" => counts,
          "schedule" => shown.map { |item| item.except(:sort_at) }
        }.compact

        toon = Ai::ToonService.encode(payload)
        "#{AiConstants::Calendar::HEADER}\n```toon\n#{toon}\n```"
      rescue StandardError => error
        Rails.logger.warn("#{AiConstants::Calendar::LOG_PREFIX} skipped: #{error.message}")
        nil
      end

      private

      def resolve_calendar_status(snapshot)
        return "not_available" if snapshot.nil?

        snapshot["connected"] == true ? "connected" : "not_connected"
      end

      def select_schedule_items(user:, snapshot:, calendar_status:, query:, zone:, zone_now:, horizon_days:, horizon_start:, horizon_end:)
        date_range = Ai::MemoryRetriever.extract_date_range(
          query,
          reference_time: Time.current,
          timezone: zone
        )
        topic_terms = extract_topic_terms(query)
        all_events = Array(snapshot&.dig("events"))

        if date_range
          calendar_items = filter_snapshot_events(all_events, window: date_range, zone: zone, zone_now: zone_now)
          reminder_items = active_reminders_in_window(user, window: date_range, zone: zone, zone_now: zone_now)
          return {
            items: (calendar_items + reminder_items).sort_by { |item| item[:sort_at] },
            checked_window: "#{format_day(date_range.begin, zone)} to #{format_day(date_range.end, zone)}",
            beyond_horizon: calendar_status == "connected" && date_range.end > horizon_end
          }
        end

        if topic_terms.any?
          search_window = horizon_start..horizon_end
          calendar_items = filter_snapshot_events(
            all_events,
            window: search_window,
            zone: zone,
            zone_now: zone_now,
            terms: topic_terms
          )
          reminder_items = active_reminders_in_window(
            user,
            window: search_window,
            zone: zone,
            zone_now: zone_now,
            terms: topic_terms
          )
          return {
            items: (calendar_items + reminder_items).sort_by { |item| item[:sort_at] },
            checked_window: "Full #{horizon_days}-day calendar horizon (topic search)",
            beyond_horizon: false
          }
        end

        general_end = [ horizon_end, (zone_now + AiConstants::Calendar::GENERAL_HORIZON_DAYS.days).end_of_day ].min
        general_window = zone_now.beginning_of_day..general_end
        calendar_items = filter_snapshot_events(all_events, window: general_window, zone: zone, zone_now: zone_now)
        reminder_items = active_reminders_in_window(user, window: general_window, zone: zone, zone_now: zone_now)
        {
          items: (calendar_items + reminder_items).sort_by { |item| item[:sort_at] },
          checked_window: "#{format_day(general_window.begin, zone)} to #{format_day(general_window.end, zone)}",
          beyond_horizon: false
        }
      end

      def extract_topic_terms(query)
        Ai::MemoryRetriever.extract_search_terms(query) - AiConstants::Calendar::GENERIC_TERMS
      end

      def deduplicate_snapshot_events(raw_events)
        seen = {}
        Array(raw_events).each do |raw|
          next unless raw.respond_to?(:to_h)

          hash = raw.to_h.stringify_keys
          title = hash["title"].to_s.gsub(/\s+/, " ").strip.truncate(240)
          starts_at = TimeService.parse_utc(hash["starts_at"])&.utc
          next if title.blank? || starts_at.nil?

          all_day = ActiveModel::Type::Boolean.new.cast(hash["all_day"]) == true
          ends_at = TimeService.parse_utc(hash["ends_at"])&.utc
          ends_at = all_day ? starts_at + 1.day : starts_at + 30.minutes if ends_at.nil? || ends_at < starts_at

          contacts = Array(hash["contacts"]).filter_map do |entry|
            if entry.respond_to?(:to_h)
              c = entry.to_h.stringify_keys
              c["name"].to_s.strip.presence || c["email"].to_s.strip.presence
            else
              entry.to_s.strip.presence
            end
          end.uniq.first(8)

          key = [ title.downcase, starts_at.to_i, ends_at.to_i, all_day ]
          candidate = {
            sort_i: starts_at.to_i,
            event: {
              "title" => title,
              "starts_at" => starts_at.iso8601,
              "ends_at" => ends_at.iso8601,
              "all_day" => all_day,
              "contacts" => contacts.presence
            }.compact
          }

          existing = seen[key]
          next if existing && Array(existing[:event]["contacts"]).size >= contacts.size

          seen[key] = candidate
        end

        seen.values.sort_by { |row| row[:sort_i] }.map { |row| row[:event] }
      end

      def filter_snapshot_events(events, window:, zone:, zone_now:, terms: nil)
        events.filter_map do |event|
          starts_at = TimeService.parse_utc(event["starts_at"])
          ends_at = TimeService.parse_utc(event["ends_at"])
          next if starts_at.nil? || ends_at.nil?

          local_start = starts_at.in_time_zone(zone)
          local_end = ends_at.in_time_zone(zone)
          next unless local_end > window.begin && local_start <= window.end

          contact_names = Array(event["contacts"]).first(8)
          if terms.present?
            searchable = "#{event['title']} #{contact_names.join(' ')}"
            next unless matches_terms?(searchable, terms)
          end

          all_day = event["all_day"] == true
          status = event_status(all_day: all_day, starts_at: local_start, ends_at: local_end, zone_now: zone_now)

          {
            sort_at: local_start.to_i,
            "title" => event["title"],
            "source" => "calendar",
            "date" => local_start.strftime("%a, %b %-d, %Y"),
            "start" => all_day ? "All day" : format_clock(local_start),
            "end" => all_day ? nil : format_clock(local_end),
            "all_day" => all_day,
            "status" => status,
            "contacts" => contact_names.presence
          }.compact
        end
      end

      def active_reminders_in_window(user, window:, zone:, zone_now:, terms: nil)
        atoms = user.atoms
                    .kept
                    .where("jsonb_array_length(COALESCE(metadata->'reminders', '[]'::jsonb)) > 0")
                    .select(:id, :title, :metadata, :updated_at)
                    .order(updated_at: :desc)
                    .limit(100)

        items = []
        atoms.each do |atom|
          Array(atom.metadata&.reminders).each do |raw|
            next unless raw.is_a?(Hash)
            next if raw[AtomConstants::ReminderKey::COMPLETED] == true

            status_key = Atom::Metadata.reminder_status_for(raw)
            next if status_key == AtomConstants::ReminderStatus::DISMISSED

            title = raw[AtomConstants::ReminderKey::TITLE].to_s.strip
            next if title.blank?

            due_local = parse_reminder_due_at(raw, zone: zone)
            next if due_local.nil? || due_local < window.begin || due_local > window.end

            if terms.present?
              searchable = "#{title} #{atom.title}"
              next unless matches_terms?(searchable, terms)
            end

            status = due_local > zone_now ? "upcoming" : "completed"
            items << {
              sort_at: due_local.to_i,
              "title" => title,
              "source" => "reminder",
              "kind" => raw[AtomConstants::ReminderKey::KIND].presence || AtomConstants::ReminderKind::TASK,
              "date" => due_local.strftime("%a, %b %-d, %Y"),
              "start" => format_clock(due_local),
              "status" => status,
              "confirmation" => status_key,
              "link" => "/atoms/#{atom.id}",
              "from_note" => atom.title
            }.compact
          end
        end
        items
      end

      def matches_terms?(text, terms)
        downcased = text.to_s.downcase
        terms.any? { |term| downcased.include?(term.downcase) }
      end

      def event_status(all_day:, starts_at:, ends_at:, zone_now:)
        if all_day
          end_day = ends_at.to_date
          today = zone_now.to_date
          return end_day < today ? "completed" : "upcoming"
        end
        return "completed" if ends_at <= zone_now
        return "in_progress" if starts_at <= zone_now && ends_at > zone_now

        "upcoming"
      end

      def format_day(time, zone)
        time.in_time_zone(zone).to_date.strftime("%b %-d, %Y")
      end

      def format_clock(local_time)
        "#{local_time.strftime('%-I:%M %p')} (#{local_time.strftime('%H:%M')})"
      end

      def parse_reminder_due_at(raw, zone:)
        due_str = raw[AtomConstants::ReminderKey::DUE_AT].presence
        parsed = TimeService.parse_utc(due_str)
        return parsed.in_time_zone(zone) if parsed

        date_str = raw[AtomConstants::ReminderKey::DATE].to_s.strip
        return nil if date_str.blank?

        date = Date.iso8601(date_str)
        zone.local(date.year, date.month, date.day, 9, 0, 0)
      rescue ArgumentError
        nil
      end
    end
  end
end
