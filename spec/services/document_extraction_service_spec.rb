# frozen_string_literal: true

require "rails_helper"

RSpec.describe DocumentExtractionService do
  describe ".extract" do
    it "extracts and cleans plain text files and truncates at MAX_CHARS" do
      file = Tempfile.new([ "notes", ".md" ])
      file.write("Line 1   \n\n\n\n#{"A" * (described_class::MAX_CHARS + 50)}")
      file.flush

      extracted = described_class.extract(file: file, extension: "md")

      expect(extracted).to start_with("Line 1\n\nA")
      expect(extracted.length).to be <= described_class::MAX_CHARS
    ensure
      file&.close!
    end

    it "extracts PDF via pdftotext when available and returns nil when missing" do
      pdf = Tempfile.new([ "doc", ".pdf" ])
      pdf.write("%PDF-1.4")
      pdf.flush

      allow(described_class).to receive(:binary_available?).with("pdftotext").and_return(true)
      allow(IO).to receive(:popen).with([ "pdftotext", "-q", "-layout", pdf.path, "-" ], err: File::NULL)
        .and_yield(StringIO.new("Invoice Total: $42.00"))

      expect(described_class.extract(file: pdf, extension: "pdf")).to eq("Invoice Total: $42.00")

      allow(described_class).to receive(:binary_available?).with("pdftotext").and_return(false)
      expect(described_class.extract(file: pdf, extension: "pdf")).to be_nil
    ensure
      pdf&.close!
    end

    it "extracts DOCX word/document.xml text and unescapes XML entities" do
      docx = Tempfile.new([ "sheet", ".docx" ])
      docx.write("PK\x03\x04")
      docx.flush

      xml = '<w:document><w:body><w:p><w:r><w:t>Hello &amp; Welcome</w:t></w:r></w:p></w:body></w:document>'
      allow(described_class).to receive(:binary_available?).with("unzip").and_return(true)
      allow(IO).to receive(:popen).with([ "unzip", "-p", docx.path, "word/document.xml" ], err: File::NULL)
        .and_yield(StringIO.new(xml))

      expect(described_class.extract(file: docx, extension: "docx")).to eq("Hello & Welcome")
    ensure
      docx&.close!
    end

    it "returns nil for missing paths, unsupported extensions, or blank content" do
      bin = Tempfile.new([ "app", ".exe" ])
      bin.write("\x00\x01")
      bin.flush

      expect(described_class.extract(file: nil, extension: "txt")).to be_nil
      expect(described_class.extract(file: bin, extension: "exe", content_type: "application/octet-stream")).to be_nil
    ensure
      bin&.close!
    end

    it "extracts RTF, XLSX, and PPTX documents and reports truncation accurately" do
      rtf = Tempfile.new([ "memo", ".rtf" ])
      rtf.write('{\rtf1\ansi{\fonttbl\f0 Helvetica;}Board\par Budget $15k approved}')
      rtf.flush
      expect(described_class.extract(file: rtf, extension: "rtf")).to include("Board", "Budget $15k approved")

      long_txt = Tempfile.new([ "big", ".txt" ])
      long_txt.write("B" * (described_class::MAX_CHARS + 25))
      long_txt.flush
      info = described_class.extract_with_info(file: long_txt, extension: "txt")
      expect(info[:truncated]).to be(true)
      expect(info[:original_chars]).to eq(described_class::MAX_CHARS + 25)
      expect(info[:text].length).to be <= described_class::MAX_CHARS

      xlsx = Tempfile.new([ "book", ".xlsx" ])
      xlsx.write("PK\x03\x04")
      xlsx.flush
      allow(described_class).to receive(:binary_available?).with("unzip").and_return(true)
      allow(IO).to receive(:popen).with([ "unzip", "-Z1", xlsx.path ], err: File::NULL)
        .and_yield(StringIO.new("xl/sharedStrings.xml\nxl/worksheets/sheet1.xml\n"))
      allow(IO).to receive(:popen).with([ "unzip", "-p", xlsx.path, "xl/sharedStrings.xml" ], err: File::NULL)
        .and_yield(StringIO.new("<sst><si><t>Revenue Q4</t></si></sst>"))
      allow(IO).to receive(:popen).with([ "unzip", "-p", xlsx.path, "xl/worksheets/sheet1.xml" ], err: File::NULL)
        .and_yield(StringIO.new("<worksheet><sheetData><row><c><v>120000</v></c></row></sheetData></worksheet>"))
      expect(described_class.extract(file: xlsx, extension: "xlsx")).to include("Revenue Q4", "120000")

      pptx = Tempfile.new([ "deck", ".pptx" ])
      pptx.write("PK\x03\x04")
      pptx.flush
      allow(IO).to receive(:popen).with([ "unzip", "-Z1", pptx.path ], err: File::NULL)
        .and_yield(StringIO.new("ppt/slides/slide1.xml\n"))
      allow(IO).to receive(:popen).with([ "unzip", "-p", pptx.path, "ppt/slides/slide1.xml" ], err: File::NULL)
        .and_yield(StringIO.new("<p:sld><a:p><a:r><a:t>Roadmap Milestones</a:t></a:r></a:p></p:sld>"))
      expect(described_class.extract(file: pptx, extension: "pptx")).to include("Slide 1", "Roadmap Milestones")
    ensure
      rtf&.close!
      long_txt&.close!
      xlsx&.close!
      pptx&.close!
    end
  end
end
