# frozen_string_literal: true

# Best-effort text extraction for uploaded documents (PDF via poppler's
# pdftotext, DOCX/XLSX/PPTX via unzip, RTF, and plain-text formats) so Ask
# AtomicOS and summarization can read full documents. Never raises; returns nil
# when a file cannot be parsed locally.
class DocumentExtractionService
  MAX_CHARS = 120_000
  READ_BYTES = 2_000_000

  PLAIN_TEXT_EXTENSIONS = %w[
    txt text md markdown csv tsv json xml log yml yaml ini cfg conf
  ].freeze

  # Returns the extracted text string, or nil.
  def self.extract(file:, extension:, content_type: nil)
    extract_with_info(file: file, extension: extension, content_type: content_type)&.dig(:text)
  end

  # Returns { text:, truncated:, original_chars: } or nil when nothing is extracted.
  def self.extract_with_info(file:, extension:, content_type: nil)
    path = file_path(file)
    return nil if path.blank? || !File.exist?(path)

    ext = extension.to_s.downcase
    text =
      case ext
      when "pdf" then extract_pdf(path)
      when "docx" then extract_docx(path)
      when "xlsx" then extract_xlsx(path)
      when "pptx" then extract_pptx(path)
      when "rtf" then extract_rtf(path)
      else
        if PLAIN_TEXT_EXTENSIONS.include?(ext) ||
           content_type.to_s.downcase.start_with?("text/")
          read_text(path)
        end
      end

    return nil if text.blank?

    cleaned = text.force_encoding("UTF-8").scrub(" ")
    cleaned = cleaned.gsub(/[ \t]+\n/, "\n").gsub(/\n{3,}/, "\n\n").strip
    return nil if cleaned.blank?

    original_chars = cleaned.length
    truncated = original_chars > MAX_CHARS
    final_text = truncated ? cleaned.truncate(MAX_CHARS, omission: "…") : cleaned
    {
      text: final_text,
      truncated: truncated,
      original_chars: original_chars
    }
  rescue StandardError => e
    Rails.logger.warn("[DocumentExtraction] #{e.class}: #{e.message}")
    nil
  end

  def self.file_path(file)
    if file.respond_to?(:tempfile) && file.tempfile
      file.tempfile.path
    elsif file.respond_to?(:path)
      file.path
    end
  end
  private_class_method :file_path

  def self.extract_pdf(path)
    return nil unless binary_available?("pdftotext")

    out = nil
    IO.popen([ "pdftotext", "-q", "-layout", path, "-" ], err: File::NULL) do |io|
      out = io.read(READ_BYTES)
    end
    out.presence
  end
  private_class_method :extract_pdf

  # DOCX is a zip; pull word/document.xml and strip the markup.
  def self.extract_docx(path)
    xml = unzip_entry(path, "word/document.xml")
    return nil if xml.blank?

    strip_office_xml(xml, break_tags: %r{</w:p>|<w:br\s*/?>})
  end
  private_class_method :extract_docx

  def self.extract_xlsx(path)
    entries = unzip_list(path)
    return nil if entries.empty?

    sections = []
    if entries.include?("xl/sharedStrings.xml")
      shared_xml = unzip_entry(path, "xl/sharedStrings.xml")
      shared_text = strip_office_xml(shared_xml, break_tags: %r{</si>|</t>})
      sections << shared_text if shared_text.present?
    end

    sheet_entries = entries.select { |name| name.match?(%r{\Axl/worksheets/sheet\d+\.xml\z}) }
                           .sort_by { |name| name[/sheet(\d+)\.xml/, 1].to_i }
    sheet_entries.each do |entry|
      sheet_xml = unzip_entry(path, entry)
      sheet_text = strip_office_xml(sheet_xml, break_tags: %r{</row>|</c>})
      sections << sheet_text if sheet_text.present?
    end

    sections.join("\n\n").presence
  end
  private_class_method :extract_xlsx

  def self.extract_pptx(path)
    entries = unzip_list(path)
    slide_entries = entries.select { |name| name.match?(%r{\Appt/slides/slide\d+\.xml\z}) }
                           .sort_by { |name| name[/slide(\d+)\.xml/, 1].to_i }
    return nil if slide_entries.empty?

    slides = slide_entries.filter_map.with_index(1) do |entry, number|
      slide_xml = unzip_entry(path, entry)
      slide_text = strip_office_xml(slide_xml, break_tags: %r{</a:p>|</p>|<a:br\s*/?>})
      next if slide_text.blank?

      "Slide #{number}\n#{slide_text}"
    end

    slides.join("\n\n").presence
  end
  private_class_method :extract_pptx

  def self.extract_rtf(path)
    raw = File.binread(path, READ_BYTES).to_s.force_encoding("UTF-8").scrub(" ")
    return nil if raw.blank?

    text = raw
           .gsub(/\{\\(?:fonttbl|colortbl|stylesheet|info|pict|object)[^{}]*(?:\{[^{}]*\}[^{}]*)*\}/m, " ")
           .gsub(/\\par\b|\\line\b/, "\n")
           .gsub(/\\tab\b/, " ")
           .gsub(/\\'[0-9a-fA-F]{2}/, "")
           .gsub(/\\[a-zA-Z]+-?\d* ?/, "")
           .tr("{}", "")
    text.presence
  end
  private_class_method :extract_rtf

  def self.unzip_list(path)
    return [] unless binary_available?("unzip")

    out = nil
    IO.popen([ "unzip", "-Z1", path ], err: File::NULL) do |io|
      out = io.read
    end
    out.to_s.lines.map(&:strip).reject(&:blank?)
  end
  private_class_method :unzip_list

  def self.unzip_entry(path, entry)
    return nil unless binary_available?("unzip")

    xml = nil
    IO.popen([ "unzip", "-p", path, entry ], err: File::NULL) do |io|
      xml = io.read(READ_BYTES)
    end
    xml.presence
  end
  private_class_method :unzip_entry

  def self.strip_office_xml(xml, break_tags:)
    xml.to_s
       .gsub(break_tags, "\n")
       .gsub(%r{<[^>]+>}, " ")
       .gsub("&amp;", "&").gsub("&lt;", "<").gsub("&gt;", ">")
       .gsub("&quot;", '"').gsub("&apos;", "'")
       .gsub(/[ \t]{2,}/, " ")
       .presence
  end
  private_class_method :strip_office_xml

  def self.read_text(path)
    File.binread(path, READ_BYTES).to_s
  end
  private_class_method :read_text

  def self.binary_available?(name)
    @binary_cache ||= {}
    return @binary_cache[name] unless @binary_cache[name].nil?

    @binary_cache[name] = system("which #{name} > /dev/null 2>&1") || false
  end
  private_class_method :binary_available?
end
