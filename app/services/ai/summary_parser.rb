# frozen_string_literal: true

# app/services/ai/summary_parser.rb
#
# SUMMARIZE_MARKDOWN asks the model to append machine-readable trailers:
#   - Optional ```toon reminders[N]{title,kind,date,time,window}: block
#   - Optional ```toon smart_notes[N]: "..." block (compact auto keynotes)
#   - Keywords: ...
#   - Entities: ...
#
# This parser strips those trailers out of the human summary text and resolves
# every reminder into a deterministic UTC schedule inside atom.metadata["reminders"],
# while storing compact auto keynote notes in atom.metadata["smart_notes"] without
# ever altering user-written atom.note.
module Ai
  class SummaryParser
    KEYWORDS_LINE = /\A\s*[*_`\s]*keywords[*_`\s]*:?[*_`\s]*(.+)\z/i
    ENTITIES_LINE = /\A\s*[*_`\s]*entities[*_`\s]*:?[*_`\s]*(.+)\z/i
    SMART_NOTES_LINE = /\A\s*[*_`\s]*smart[\s_-]*notes[*_`\s]*:?[*_`\s]*(.+)\z/i
    TOON_FENCED_BLOCK = /```toon\s*\n(.*?)\n```/mi
    UNFENCED_REMINDERS_BLOCK = /^(reminders\[\d+\][^\n]*\n(?:[ \t]+[^\n]+\n?)+)/mi
    UNFENCED_SMART_NOTES_BLOCK = /^(smart_notes\[\d+\]:[^\n]*(?:\n[ \t]+[^\n]+)*)/mi
    MYANMAR_DIGIT_FROM = "၀၁၂၃၄၅၆၇၈၉".freeze
    MYANMAR_DIGIT_TO   = "0123456789".freeze

    WEEKDAY_NAMES = {
      "sunday" => :sunday, "sun" => :sunday,
      "monday" => :monday, "mon" => :monday,
      "tuesday" => :tuesday, "tue" => :tuesday, "tues" => :tuesday,
      "wednesday" => :wednesday, "wed" => :wednesday,
      "thursday" => :thursday, "thu" => :thursday, "thur" => :thursday, "thurs" => :thursday,
      "friday" => :friday, "fri" => :friday,
      "saturday" => :saturday, "sat" => :saturday
    }.freeze

    MYANMAR_WEEKDAY_NAMES = {
      "တနင်္ဂနွေ" => :sunday,
      "တနင်္လာ" => :monday,
      "အင်္ဂါ" => :tuesday,
      "ဗုဒ္ဓဟူး" => :wednesday,
      "ကြာသပတေး" => :thursday,
      "သောကြာ" => :friday,
      "စနေ" => :saturday
    }.freeze

    WEEKDAY_NUMBERS = {
      sunday: 0, monday: 1, tuesday: 2, wednesday: 3, thursday: 4, friday: 5, saturday: 6
    }.freeze

    WEEKDAY_ALTERNATION = WEEKDAY_NAMES.keys.sort_by { |k| -k.length }.join("|").freeze

    Result = Struct.new(:text, :title, :reminders, :smart_notes, :keywords, :entities, keyword_init: true)

    # Parses an AI summary in the context of an Atom (reusing its stored device
    # timezone and user's meeting reminder lead time).
    def self.parse_for_atom(summary, atom, timezone: nil, reference_date: nil, rng: Random.new)
      effective_tz = timezone.presence || atom&.metadata&.timezone.presence || Current.timezone
      lead = atom&.user&.preferences&.alert_lead_minutes ||
             AiConstants::Summary::DEFAULT_MEETING_LEAD_MINUTES
      parse(
        summary,
        timezone: effective_tz,
        meeting_lead_minutes: lead,
        reference_date: reference_date,
        rng: rng
      )
    end

    # Returns a Result with cleaned summary text, extracted title, resolved
    # reminders array, compact smart_notes array, keywords, and entities.
    def self.parse(summary, timezone: nil, meeting_lead_minutes: AiConstants::Summary::DEFAULT_MEETING_LEAD_MINUTES, reference_date: nil, rng: Random.new)
      text = summary.to_s.dup
      ref_date = reference_date || current_local_time(timezone).to_date
      reminders, smart_notes = extract_toon_trailers!(
        text,
        timezone: timezone,
        meeting_lead_minutes: meeting_lead_minutes,
        reference_date: ref_date,
        rng: rng
      )

      lines = text.split("\n")
      keywords = extract_keywords!(lines)
      entities = extract_entities!(lines)
      smart_notes = extract_smart_notes_line!(lines) if smart_notes.empty?

      cleaned = lines.join("\n").strip
      Result.new(
        text: cleaned,
        title: extract_title(cleaned),
        reminders: reminders,
        smart_notes: smart_notes,
        keywords: keywords,
        entities: entities
      )
    end

    def self.extract_toon_trailers!(text, timezone:, meeting_lead_minutes:, reference_date:, rng:)
      raw_reminder_rows = []
      raw_smart_note_items = []

      text.gsub!(TOON_FENCED_BLOCK) do |full_match|
        inner = Regexp.last_match(1).to_s.strip
        has_reminders = inner.match?(/reminders\[\d+\]/i)
        has_smart_notes = inner.match?(/smart_notes\[\d+\]/i)
        next full_match unless has_reminders || has_smart_notes

        extract_sections_from_toon(inner, raw_reminder_rows, raw_smart_note_items)
        ""
      end

      if raw_reminder_rows.empty? && (unfenced = text.match(UNFENCED_REMINDERS_BLOCK))
        decoded = safe_toon_decode(unfenced[1].to_s.strip)
        raw_reminder_rows.concat(Array(decoded[AtomConstants::MetadataKey::REMINDERS])) if decoded.is_a?(Hash)
        text.sub!(UNFENCED_REMINDERS_BLOCK, "")
      end

      if raw_smart_note_items.empty? && (unfenced_notes = text.match(UNFENCED_SMART_NOTES_BLOCK))
        decoded = safe_toon_decode(unfenced_notes[1].to_s.strip)
        raw_smart_note_items.concat(Array(decoded[AtomConstants::MetadataKey::SMART_NOTES])) if decoded.is_a?(Hash)
        text.sub!(UNFENCED_SMART_NOTES_BLOCK, "")
      end

      tz_label = normalized_timezone_label(timezone)
      reminders = raw_reminder_rows.each_with_index.filter_map do |row, idx|
        next unless row.is_a?(Hash)

        build_reminder(
          row,
          index: idx + 1,
          timezone: timezone,
          tz_label: tz_label,
          meeting_lead_minutes: meeting_lead_minutes,
          reference_date: reference_date,
          rng: rng
        )
      end

      [ reminders, normalize_smart_notes(raw_smart_note_items) ]
    rescue StandardError
      [ [], [] ]
    end

    def self.extract_sections_from_toon(inner, raw_reminder_rows, raw_smart_note_items)
      chunks = []
      current = +""

      inner.each_line do |line|
        if line.match?(/\A\s*(?:reminders|smart_notes)\[\d+\]/i) && !line.start_with?("  ")
          chunks << current.strip if current.present?
          current = +line
        else
          current << line
        end
      end
      chunks << current.strip if current.present?

      chunks.each do |chunk|
        decoded = safe_toon_decode(chunk)
        next unless decoded.is_a?(Hash)

        raw_reminder_rows.concat(Array(decoded[AtomConstants::MetadataKey::REMINDERS]))
        raw_smart_note_items.concat(Array(decoded[AtomConstants::MetadataKey::SMART_NOTES]))
      end
    end

    def self.safe_toon_decode(raw_toon)
      Ai::ToonService.decode(raw_toon)
    rescue StandardError
      nil
    end

    def self.build_reminder(row, index:, timezone:, tz_label:, meeting_lead_minutes:, reference_date:, rng:)
      title = row[AtomConstants::ReminderKey::TITLE].to_s.strip
      raw_date = normalize_digits(row[AtomConstants::ReminderKey::DATE].to_s.strip)
      raw_time = normalize_digits(row[AtomConstants::ReminderKey::TIME].to_s.strip)
      raw_window = normalize_digits(row[AtomConstants::ReminderKey::WINDOW].to_s.strip)
      return nil if title.blank?

      date, inferred_window, inferred_time = resolve_date_context(
        raw_date: raw_date,
        raw_window: raw_window,
        reference_date: reference_date
      )
      return nil unless date

      kind = normalize_kind(row[AtomConstants::ReminderKey::KIND])

      exact_hour, exact_min = parse_clock_time(raw_time.presence || inferred_time.to_s)
      if exact_hour
        window = AtomConstants::ReminderWindow::EXACT
        hour = exact_hour
        minute = exact_min
        time_str = format("%02d:%02d", hour, minute)
      else
        window = resolve_window(raw_window) || inferred_window || AtomConstants::ReminderWindow::MORNING
        minute_of_day = pick_minute_in_window(window, date: date, timezone: timezone, rng: rng)
        hour = minute_of_day / 60
        minute = minute_of_day % 60
        time_str = nil
      end

      due_utc = local_to_utc(date, hour, minute, timezone)
      return nil unless due_utc

      remind_utc =
        if window == AtomConstants::ReminderWindow::EXACT
          lead =
            if kind == AtomConstants::ReminderKind::MEETING
              meeting_lead_minutes.to_i.positive? ? meeting_lead_minutes.to_i : AiConstants::Summary::DEFAULT_MEETING_LEAD_MINUTES
            else
              AiConstants::Summary::DEFAULT_TASK_LEAD_MINUTES
            end
          due_utc - lead.minutes
        else
          # Fuzzy time-of-day reminders pick a natural local slot inside the window directly.
          due_utc
        end

      {
        AtomConstants::ReminderKey::ID => "rem_#{index}",
        AtomConstants::ReminderKey::TITLE => title.truncate(AiConstants::Summary::MAX_REMINDER_TITLE_LENGTH, separator: " ", omission: "…"),
        AtomConstants::ReminderKey::KIND => kind,
        AtomConstants::ReminderKey::STATUS => AtomConstants::ReminderStatus::PROPOSED,
        AtomConstants::ReminderKey::DATE => date.iso8601,
        AtomConstants::ReminderKey::TIME => time_str,
        AtomConstants::ReminderKey::WINDOW => window,
        AtomConstants::ReminderKey::TIMEZONE => tz_label,
        AtomConstants::ReminderKey::DUE_AT => due_utc.iso8601,
        AtomConstants::ReminderKey::REMIND_AT => remind_utc.iso8601
      }
    end

    # Resolves date, optional window, and optional embedded clock time from raw
    # TOON date/window values (supports ISO dates as well as natural phrases
    # like "tomorrow morning", "next tuesday evening", "tonight", "in 3 days").
    def self.resolve_date_context(raw_date:, raw_window:, reference_date:)
      combined = [ raw_date, raw_window ].reject(&:blank?).join(" ").strip
      return [ nil, nil, nil ] if combined.blank?

      inferred_time = extract_embedded_time(combined)
      inferred_window = resolve_window(raw_date) || resolve_window(raw_window)

      date = parse_iso_date(raw_date) || parse_relative_date(raw_date, reference_date)
      date ||= parse_relative_date(combined, reference_date)

      [ date, inferred_window, inferred_time ]
    end

    def self.resolve_window(value)
      clean = value.to_s.strip.downcase
      return nil if clean.blank? || clean == AtomConstants::ReminderWindow::EXACT
      return clean if AiConstants::Summary::TIME_WINDOWS.key?(clean)

      AiConstants::Summary::WINDOW_ALIASES.each do |pattern, window|
        return window if clean.match?(pattern)
      end

      nil
    end

    def self.pick_minute_in_window(window, date:, timezone:, rng:)
      range = AiConstants::Summary::TIME_WINDOWS.fetch(window)
      local_now = current_local_time(timezone)
      if date == local_now.to_date
        now_minute = (local_now.hour * 60) + local_now.min + 1
        if now_minute > range.begin && now_minute < range.end
          return rng.rand(now_minute...range.end)
        end
      end

      rng.rand(range)
    end

    def self.normalize_digits(str)
      str.to_s.tr(MYANMAR_DIGIT_FROM, MYANMAR_DIGIT_TO)
    end

    def self.normalize_kind(raw_kind)
      clean = raw_kind.to_s.strip.downcase
      return clean if AtomConstants::ReminderKind::ALL.include?(clean)
      return AtomConstants::ReminderKind::MEETING if clean.match?(/meeting|call|sync|အစည်းအဝေး/)

      AtomConstants::ReminderKind::TASK
    end

    def self.parse_iso_date(str)
      match = normalize_digits(str).strip.match(/\A(\d{4})[-\/](\d{2})[-\/](\d{2})\z/)
      return nil unless match

      Date.new(match[1].to_i, match[2].to_i, match[3].to_i)
    rescue Date::Error
      nil
    end

    def self.parse_relative_date(str, ref)
      clean = normalize_digits(str).strip.downcase
      return nil if clean.blank?

      return ref + 2 if clean.match?(/\bday\s+after\s+tomorrow\b/) || clean.include?("သန်ဘက်ခါ")
      return ref + 1 if clean.match?(/\b(?:tomorrow|tmr|tmrw)\b/) || clean.include?("မနက်ဖြန်")
      return ref if clean.match?(/\b(?:today|tonight|this\s+(?:morning|afternoon|evening))\b/) ||
                    clean.include?("ဒီနေ့") || clean.include?("ယနေ့") || clean.include?("ဒီည")

      if (m = clean.match(/\bin\s+(\d+)\s+days?\b/))
        return ref + m[1].to_i
      end
      if (m = clean.match(/\bin\s+(\d+)\s+weeks?\b/))
        return ref + (m[1].to_i * 7)
      end
      return ref + 7 if clean.match?(/\b(?:in\s+a\s+week|next\s+week)\b/) || clean.include?("နောက်တစ်ပတ်")

      if (m = clean.match(/\b(?:(this|next)\s+)?(#{WEEKDAY_ALTERNATION})\b/))
        return resolve_weekday(m[2], modifier: m[1], ref: ref)
      end

      MYANMAR_WEEKDAY_NAMES.each do |mm_day, sym|
        next unless clean.include?(mm_day)

        modifier = clean.include?("နောက်") ? "next" : nil
        return resolve_weekday(sym.to_s, modifier: modifier, ref: ref)
      end

      nil
    end

    def self.resolve_weekday(name, modifier:, ref:)
      sym = WEEKDAY_NAMES[name.to_s.downcase]
      return nil unless sym

      return ref.next_week(sym) if modifier == "next"

      target_wday = WEEKDAY_NUMBERS[sym]
      days_ahead = (target_wday - ref.wday) % 7
      days_ahead = 7 if days_ahead.zero? && modifier.nil?
      ref + days_ahead
    end

    def self.extract_embedded_time(text)
      match = text.to_s.match(/\b(\d{1,2}(?::\d{2})?\s*(?:am|pm)|\d{1,2}:\d{2}|noon|midnight)\b/i)
      match ? match[1] : nil
    end

    def self.parse_clock_time(str)
      clean = str.to_s.strip.downcase
      return nil if clean.blank?
      return [ 12, 0 ] if clean == "noon"
      return [ 0, 0 ] if clean == "midnight"

      if (meridiem_match = clean.match(/\A(\d{1,2})(?::(\d{2}))?\s*(am|pm)\z/))
        hour = meridiem_match[1].to_i
        minute = (meridiem_match[2] || 0).to_i
        return nil unless hour.between?(1, 12) && minute.between?(0, 59)

        hour = 0 if hour == 12 && meridiem_match[3] == "am"
        hour += 12 if hour < 12 && meridiem_match[3] == "pm"
        return [ hour, minute ]
      end

      match = clean.match(/\A(\d{1,2}):(\d{2})\z/)
      return nil unless match

      hour = match[1].to_i
      minute = match[2].to_i
      return nil unless hour.between?(0, 23) && minute.between?(0, 59)

      [ hour, minute ]
    end

    def self.current_local_time(timezone)
      tz_str = timezone.to_s.strip
      if tz_str.match?(/\A[+-]\d{2}:\d{2}\z/)
        return Time.current.getlocal(tz_str)
      end

      zone = (tz_str.present? ? ActiveSupport::TimeZone[tz_str] : nil) || Time.zone
      zone.now
    end

    def self.local_to_utc(date, hour, minute, timezone)
      tz_str = timezone.to_s.strip
      if tz_str.match?(/\A[+-]\d{2}:\d{2}\z/)
        return Time.new(date.year, date.month, date.day, hour, minute, 0, tz_str).utc
      end

      zone = (tz_str.present? ? ActiveSupport::TimeZone[tz_str] : nil) || Time.zone
      zone.local(date.year, date.month, date.day, hour, minute, 0).utc
    rescue ArgumentError
      Time.zone.local(date.year, date.month, date.day, hour, minute, 0).utc
    end

    def self.normalized_timezone_label(timezone)
      tz_str = timezone.to_s.strip
      return tz_str if tz_str.match?(/\A[+-]\d{2}:\d{2}\z/)
      return tz_str if tz_str.present? && ActiveSupport::TimeZone[tz_str].present?

      Time.zone.name
    end

    def self.extract_keywords!(lines)
      index = lines.index { |line| line.match?(KEYWORDS_LINE) }
      return [] unless index

      raw = lines.delete_at(index).match(KEYWORDS_LINE)[1].to_s
      raw.split(",")
         .map { |term| term.gsub(/\A[*_`\s]+|[*_`\s]+\z/, "").strip }
         .reject(&:blank?)
         .uniq
         .first(AiConstants::Summary::MAX_KEYWORDS)
    end

    def self.extract_entities!(lines)
      index = lines.index { |line| line.match?(ENTITIES_LINE) }
      return {} unless index

      raw = lines.delete_at(index).match(ENTITIES_LINE)[1].to_s
      parsed = {}
      raw.split("|").each do |bucket|
        label, values = bucket.split(":", 2)
        next if label.blank? || values.blank?

        key = label.strip.downcase
        next unless AiConstants::Summary::VALID_ENTITY_KEYS.include?(key)

        list = values.split(",").map(&:strip).reject { |v| v.blank? || v.casecmp("none").zero? }.uniq
        parsed[key] = list if list.any?
      end
      parsed
    end

    def self.extract_smart_notes_line!(lines)
      index = lines.index { |line| line.match?(SMART_NOTES_LINE) }
      return [] unless index

      raw = lines.delete_at(index).match(SMART_NOTES_LINE)[1].to_s
      normalize_smart_notes(raw.split(/[|;,]/))
    end

    def self.normalize_smart_notes(raw_items)
      seen = {}
      normalized = []

      Array(raw_items).each do |entry|
        clean = entry.to_s
                     .gsub(/\A[\s\-*•"`']+|[\s"`']+\z/, "")
                     .gsub(/\s+/, " ")
                     .strip
        next if clean.blank?

        truncated = clean.truncate(AiConstants::Summary::MAX_SMART_NOTE_LENGTH, separator: " ", omission: "…")
        key = truncated.downcase
        next if seen[key]

        seen[key] = true
        normalized << truncated
        break if normalized.size >= AiConstants::Summary::MAX_SMART_NOTES
      end

      normalized
    end

    # Extracts a clean, concise title from the first non-empty line (typically
    # a markdown heading or bold title produced by SUMMARIZE_MARKDOWN).
    def self.extract_title(cleaned_text)
      first_line = cleaned_text.to_s.split("\n").map(&:strip).find(&:present?)
      return nil if first_line.blank?

      title = first_line
              .sub(/\A#+\s*/, "")
              .sub(/\A[-*•]\s+/, "")
              .gsub(/\*\*|__|`/, "")
              .gsub(/\A[*_]+|[*_]+\z/, "")
              .sub(/[:：]\s*\z/, "")
              .gsub(/\s+/, " ")
              .strip

      return nil if title.blank?

      title.truncate(AiConstants::Summary::MAX_TITLE_LENGTH, separator: " ", omission: "…")
    end
  end
end
