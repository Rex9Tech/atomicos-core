# frozen_string_literal: true

require "rails_helper"

RSpec.describe ContentFetchService do
  describe ".parse_uri" do
    it "accepts HTTP/HTTPS URLs and rejects unsafe or invalid URIs" do
      expect(described_class.parse_uri("https://example.com/article")).to be_a(URI::HTTPS)
      expect(described_class.parse_uri("http://example.com")).to be_a(URI::HTTP)
      expect(described_class.parse_uri("ftp://example.com/file")).to be_nil
      expect(described_class.parse_uri("javascript:alert(1)")).to be_nil
      expect(described_class.parse_uri("not a url")).to be_nil
    end
  end

  describe ".fetch" do
    it "returns invalid_url immediately for non-HTTP URLs" do
      result = described_class.fetch("mailto:test@example.com")
      expect(result.error).to eq("invalid_url")
    end

    it "extracts og:title, description fallback, and clean body text from 200 HTML responses" do
      html = <<~HTML
        <html>
          <head>
            <title>Fallback Title</title>
            <meta property="og:title" content="Launch &amp; Notes" />
            <meta name="description" content="Quarterly announcement" />
            <style>.hidden { display: none; }</style>
          </head>
          <body>
            <script>console.log("ignore")</script>
            <h1>Hello World</h1>
            <p>Shipped &lt;faster&gt; today.</p>
          </body>
        </html>
      HTML

      http_ok = Net::HTTPOK.new("1.1", "200", "OK")
      allow(http_ok).to receive(:body).and_return(html)
      http = instance_double(Net::HTTP, request: http_ok)
      allow(http).to receive(:use_ssl=)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(Net::HTTP).to receive(:new).and_return(http)

      result = described_class.fetch("https://example.com/launch")

      expect(result.error).to be_nil
      expect(result.title).to eq("Launch & Notes")
      expect(result.description).to eq("Quarterly announcement")
      expect(result.text).to include("Hello World", "Shipped <faster> today.")
      expect(result.text).not_to include("console.log", "display: none")
    end

    it "follows relative redirects and handles non-success or network failures safely" do
      redirect = Net::HTTPFound.new("1.1", "302", "Found")
      redirect["location"] = "/final"
      ok = Net::HTTPOK.new("1.1", "200", "OK")
      allow(ok).to receive(:body).and_return("<html><title>Redirected</title><body>Done</body></html>")

      http = instance_double(Net::HTTP)
      allow(http).to receive(:use_ssl=)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(http).to receive(:request).and_return(redirect, ok)
      allow(Net::HTTP).to receive(:new).and_return(http)

      result = described_class.fetch("https://example.com/start")
      expect(result.title).to eq("Redirected")

      allow(Net::HTTP).to receive(:new).and_raise(Errno::ECONNREFUSED, "refused")
      err_result = described_class.fetch("https://example.com/down")
      expect(err_result.error).to include("refused")
    end
  end
end
