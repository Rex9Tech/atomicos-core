# app/services/ai/summary_parser.rb
#
# SUMMARIZE_MARKDOWN asks the model to append a machine-readable trailer when
# the conversation mentions a next meeting:
#
#   Next meeting: 2026-12-02 15:30
#
# This parser splits that trailer out of the human summary text so the date
# can live on the atom as a real datetime (atoms.next_meeting_at) — used by
# the mobile app to create the next meeting in the user's calendar.
module Ai
  class SummaryParser
    # A standalone line: optional markdown decorations around the label, a
    # YYYY-MM-DD date, an optional 24-hour time.
    NEXT_MEETING_LINE =
      /\A\s*[*_`\s]*next meeting[*_`\s]*:?[*_`\s]*(\d{4})-(\d{2})-(\d{2})(?:[ T]+(\d{1,2}):(\d{2}))?\s*\z/i

    Result = Struct.new(:text, :title, :next_meeting_at, keyword_init: true)

    # Returns a Result with the cleaned summary text, an extracted short title
    # from the summary's heading (for auto-renaming generic atom titles), and
    # the parsed next-meeting datetime (wall-clock in the app timezone) or nil.
    def self.parse(summary)
      text = summary.to_s
      lines = text.split("\n")

      next_meeting_at = nil
      index = lines.index { |line| line.match?(NEXT_MEETING_LINE) }
      if index
        match = lines[index].match(NEXT_MEETING_LINE)
        begin
          date = Date.new(match[1].to_i, match[2].to_i, match[3].to_i)
          hour = match[4] ? match[4].to_i : 9
          minute = match[5] ? match[5].to_i : 0
          next_meeting_at = Time.zone.local(date.year, date.month, date.day, hour, minute)
          lines.delete_at(index)
        rescue Date::Error
          next_meeting_at = nil
        end
      end

      cleaned = lines.join("\n").strip
      Result.new(
        text: cleaned,
        title: extract_title(cleaned),
        next_meeting_at: next_meeting_at
      )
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

      title.truncate(80, separator: " ", omission: "…")
    end
  end
end
