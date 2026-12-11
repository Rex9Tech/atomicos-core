# frozen_string_literal: true

require "erb"
require "open3"
require "uri"

module Atoms
  # Builds social link preview metadata and dynamically renders a 1200x630
  # Open Graph PNG card for shared atoms.
  class SharePreviewService
    IMAGE_WIDTH = 1200
    IMAGE_HEIGHT = 630
    MAX_DESCRIPTION_CHARS = 180
    MAX_TITLE_CHARS_PER_LINE = 38
    MAX_SUMMARY_CHARS_PER_LINE = 64
    RSVG_CONVERT = "rsvg-convert".freeze
    FONT_FAMILY = "DejaVu Sans, Noto Sans Myanmar, Padauk, Myanmar MN, Inter, -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif".freeze

    class << self
      def build_metadata(atom, token: nil)
        site_name = brand_name
        resolved_token = atom&.share_token.presence || token.to_s.presence
        canonical_url = if resolved_token
          AppConfig.client_url(AtomConstants::Share.path_for(resolved_token))
        else
          AppConfig::CLIENT_BASE_URL
        end

        excerpt = extract_summary_excerpt(atom)
        description = excerpt.presence || "Shared notes on #{site_name}"
        image_segment = resolved_token || "preview"

        {
          site_name: site_name,
          canonical_url: canonical_url,
          title: atom&.title.presence || site_name,
          description: description,
          og_image_url: AppConfig.server_url("/v1/shared-atoms/#{ERB::Util.url_encode(image_segment)}/og-image.png")
        }
      end

      def render_og_image_png(atom)
        svg = build_svg(atom)
        stdout, stderr, status = Open3.capture3(
          RSVG_CONVERT,
          "-f", "png",
          "-w", IMAGE_WIDTH.to_s,
          "-h", IMAGE_HEIGHT.to_s,
          stdin_data: svg,
          binmode: true
        )
        unless status.success? && stdout.present?
          detail = stderr.to_s.strip.last(200).presence || "rsvg-convert failed"
          raise StandardError, "OG image render failed: #{detail}"
        end

        stdout
      rescue Errno::ENOENT
        raise StandardError, "OG image render failed: #{RSVG_CONVERT} is not installed"
      end

      private

      def brand_name
        AppConfig::APP_NAME.presence ||
          Rails.application.class.module_parent_name.sub(/Core\z/, "")
      end

      def brand_domain
        AppConfig::PRODUCT_DOMAIN.presence ||
          URI.parse(AppConfig::CLIENT_BASE_URL).host
      rescue URI::InvalidURIError
        ""
      end

      def extract_summary_excerpt(atom)
        return "" if atom.blank?

        normalized_title = normalize_heading(atom.title)
        raw_blocks = Array(atom.summary_blocks).filter_map do |block|
          raw = block.is_a?(Hash) ? (block["text"] || block[:text] || block["content"] || block[:content]) : block.to_s
          cleaned = strip_markdown(raw.to_s)
          next if cleaned.blank?

          cleaned
        end
        return "" if raw_blocks.empty?

        if normalized_title.present? && normalize_heading(raw_blocks.first) == normalized_title
          raw_blocks = raw_blocks.drop(1)
        end
        return "" if raw_blocks.empty?

        plain = strip_leading_title_prefix(raw_blocks.join(" ").gsub(/\s+/, " ").strip, atom.title)
        return "" if plain.blank?

        truncate_text(plain, MAX_DESCRIPTION_CHARS)
      end

      def strip_leading_title_prefix(plain, title)
        clean_title = strip_markdown(title.to_s)
        return plain if clean_title.blank?

        pattern = /\A#{Regexp.escape(clean_title)}(?:[\s:.\-]+|\z)/i
        return plain unless plain.match?(pattern)

        plain.sub(pattern, "").strip
      end

      def normalize_heading(value)
        strip_markdown(value.to_s)
          .downcase
          .gsub(/[^\p{L}\p{M}\p{N}]+/, " ")
          .strip
      end

      def strip_markdown(text)
        text
          .gsub(/```[\s\S]*?```/, " ")
          .gsub(/`([^`]*)`/, '\1')
          .gsub(/\[([^\]]+)\]\([^\)]+\)/, '\1')
          .gsub(/^\s*[#>\-\*\+]+\s*/, "")
          .gsub(/(\*{1,3}|_{1,3}|~~)/, "")
          .gsub(/\s+/, " ")
          .strip
      end

      def truncate_text(text, limit)
        return text if text.length <= limit

        clipped = text[0, limit - 3]
        last_space = clipped.rindex(" ")
        base = last_space && last_space > (limit / 2) ? clipped[0, last_space] : clipped
        "#{base}..."
      end

      def wrap_lines(text, max_chars:, max_lines:)
        words = text.to_s.strip.split(/\s+/)
        return [] if words.empty?

        lines = []
        current = +""

        words.each do |word|
          if word.length > max_chars && current.empty?
            lines << "#{word[0, max_chars - 3]}..."
            break if lines.length >= max_lines
            next
          end

          candidate = current.empty? ? word : "#{current} #{word}"
          if candidate.length <= max_chars
            current = candidate
          else
            lines << current
            break if lines.length >= max_lines

            current = word
          end
        end

        if lines.length < max_lines && current.present?
          lines << current
        elsif lines.length == max_lines && words.join(" ").length > lines.join(" ").length
          last = lines[-1]
          lines[-1] = last.length >= max_chars ? "#{last[0, max_chars - 3]}..." : "#{last}..."
        end

        lines
      end

      def esc(value)
        ERB::Util.html_escape(value.to_s)
      end

      def build_svg(atom)
        site = brand_name
        domain = brand_domain
        badge_label = atom&.source == AtomConstants::Source::MEETING ? "Shared Meeting" : "Shared Note"
        title_text = atom&.title.presence || site
        title_lines = wrap_lines(title_text, max_chars: MAX_TITLE_CHARS_PER_LINE, max_lines: 2)
        summary_text = extract_summary_excerpt(atom).presence || "Shared notes and action items from #{site}."
        summary_lines = wrap_lines(summary_text, max_chars: MAX_SUMMARY_CHARS_PER_LINE, max_lines: 3)

        meta_parts = []
        timestamp = atom&.meeting_started_at || atom&.created_at
        meta_parts << timestamp.utc.strftime("%b %-d, %Y") if timestamp
        if atom&.duration_secs.to_i > 0
          mins = [ (atom.duration_secs.to_f / 60).round, 1 ].max
          meta_parts << "#{mins} min"
        end
        meta_line = meta_parts.join("  |  ")

        keywords = Array(atom&.keywords).first(3).map(&:to_s).reject(&:blank?)

        title_svg = title_lines.each_with_index.map do |line, idx|
          y = 192 + (idx * 52)
          %(<text x="96" y="#{y}" fill="#F3FAF6" font-family="#{FONT_FAMILY}" font-size="42" font-weight="700">#{esc(line)}</text>)
        end.join("\n")

        meta_y = title_lines.length > 1 ? 292 : 244
        summary_start_y = meta_y + (keywords.any? ? 94 : 62)

        keyword_svg = +""
        if keywords.any?
          cursor_x = 96
          pill_y = meta_y + 22
          keywords.each do |kw|
            trimmed = kw.length > 22 ? "#{kw[0, 19]}..." : kw
            pill_w = [ trimmed.length * 10 + 28, 72 ].max
            break if cursor_x + pill_w > 1104

            keyword_svg << <<~SVG
              <rect x="#{cursor_x}" y="#{pill_y}" width="#{pill_w}" height="32" rx="16" fill="#10B981" fill-opacity="0.14" stroke="#10B981" stroke-opacity="0.35" stroke-width="1"/>
              <text x="#{cursor_x + 14}" y="#{pill_y + 21}" fill="#6EE7B7" font-family="#{FONT_FAMILY}" font-size="15" font-weight="600">#{esc(trimmed)}</text>
            SVG
            cursor_x += pill_w + 10
          end
        end

        summary_svg = summary_lines.each_with_index.map do |line, idx|
          y = summary_start_y + 38 + (idx * 34)
          %(<text x="96" y="#{y}" fill="#C7D7CE" font-family="#{FONT_FAMILY}" font-size="22" font-weight="400">#{esc(line)}</text>)
        end.join("\n")

        badge_width = [ badge_label.length * 10 + 36, 130 ].max
        badge_x = 1104 - badge_width

        <<~SVG
          <svg xmlns="http://www.w3.org/2000/svg" width="#{IMAGE_WIDTH}" height="#{IMAGE_HEIGHT}" viewBox="0 0 #{IMAGE_WIDTH} #{IMAGE_HEIGHT}">
            <defs>
              <linearGradient id="bgGrad" x1="0" y1="0" x2="1" y2="1">
                <stop offset="0%" stop-color="#07110C"/>
                <stop offset="100%" stop-color="#0C1C14"/>
              </linearGradient>
              <linearGradient id="accentGrad" x1="0" y1="0" x2="1" y2="0">
                <stop offset="0%" stop-color="#10B981"/>
                <stop offset="100%" stop-color="#34D399"/>
              </linearGradient>
            </defs>

            <rect width="#{IMAGE_WIDTH}" height="#{IMAGE_HEIGHT}" fill="url(#bgGrad)"/>
            <rect x="48" y="42" width="1104" height="546" rx="28" fill="#0F2118" stroke="#10B981" stroke-opacity="0.24" stroke-width="1.5"/>
            <rect x="48" y="42" width="1104" height="6" rx="3" fill="url(#accentGrad)"/>

            <circle cx="114" cy="108" r="16" fill="#10B981" fill-opacity="0.16" stroke="#10B981" stroke-opacity="0.55" stroke-width="1.5"/>
            <circle cx="114" cy="108" r="6" fill="#34D399"/>
            <text x="142" y="116" fill="#E8F5EE" font-family="#{FONT_FAMILY}" font-size="22" font-weight="700">#{esc(site)}</text>

            <rect x="#{badge_x}" y="90" width="#{badge_width}" height="34" rx="17" fill="#10B981" fill-opacity="0.16" stroke="#10B981" stroke-opacity="0.4" stroke-width="1"/>
            <text x="#{badge_x + badge_width / 2}" y="112" text-anchor="middle" fill="#6EE7B7" font-family="#{FONT_FAMILY}" font-size="15" font-weight="600">#{esc(badge_label)}</text>

            #{title_svg}

            #{"<text x=\"96\" y=\"#{meta_y}\" fill=\"#8CA89A\" font-family=\"#{FONT_FAMILY}\" font-size=\"18\" font-weight=\"500\">#{esc(meta_line)}</text>" if meta_line.present?}

            #{keyword_svg}

            <line x1="96" y1="#{summary_start_y - 22}" x2="1104" y2="#{summary_start_y - 22}" stroke="#FFFFFF" stroke-opacity="0.08" stroke-width="1"/>
            <text x="96" y="#{summary_start_y + 4}" fill="#34D399" font-family="#{FONT_FAMILY}" font-size="14" font-weight="700" letter-spacing="1.8">SUMMARY</text>

            #{summary_svg}

            <line x1="96" y1="518" x2="1104" y2="518" stroke="#FFFFFF" stroke-opacity="0.08" stroke-width="1"/>
            <text x="96" y="556" fill="#8CA89A" font-family="#{FONT_FAMILY}" font-size="18" font-weight="600">#{esc(domain)}</text>

            <rect x="900" y="532" width="204" height="36" rx="18" fill="#10B981" fill-opacity="0.18" stroke="#10B981" stroke-opacity="0.45" stroke-width="1"/>
            <text x="1002" y="555" text-anchor="middle" fill="#6EE7B7" font-family="#{FONT_FAMILY}" font-size="15" font-weight="600">Open shared notes -&gt;</text>
          </svg>
        SVG
      end
    end
  end
end
