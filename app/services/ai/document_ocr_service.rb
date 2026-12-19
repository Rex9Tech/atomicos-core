# frozen_string_literal: true

require "base64"
require "json"
require "net/http"
require "uri"

# app/services/ai/document_ocr_service.rb
# Uses Gemini multimodal vision to extract readable text from scanned PDFs and
# uploaded images when local text extraction finds little or no content.
module Ai
  class DocumentOcrService
    LOG_PREFIX = "[Ai::DocumentOcrService]".freeze
    MAX_INLINE_BYTES = 15 * 1024 * 1024
    TIMEOUT_SECONDS = 90
    OCR_PROMPT = <<~PROMPT.strip.freeze
      Extract ALL readable text from this document or image verbatim.
      Preserve headings, bullet points, table rows, numbers, dates, emails, URLs, code, and names in their original language and script.
      When Burmese/Myanmar text is present, output strictly in standard Myanmar Unicode script (never Zawgyi encoding and never Latin romanization), while keeping mixed English or foreign terms verbatim in their original script.
      Return ONLY the extracted text without commentary or markdown code fences.
    PROMPT

    MIME_TYPES = {
      "pdf"  => "application/pdf",
      "png"  => "image/png",
      "jpg"  => "image/jpeg",
      "jpeg" => "image/jpeg",
      "webp" => "image/webp",
      "gif"  => "image/gif",
      "heic" => "image/heic",
      "heif" => "image/heif",
      "bmp"  => "image/bmp"
    }.freeze

    def self.supported?(extension)
      MIME_TYPES.key?(extension.to_s.downcase.delete("."))
    end

    def self.extract(path:, extension:, user: nil, metadata: {})
      return nil if path.blank? || !File.exist?(path)

      ext = extension.to_s.downcase.delete(".")
      mime_type = MIME_TYPES[ext]
      return nil unless mime_type

      api_key = AppConfig::GEMINI_API_KEY.to_s.strip
      return nil if api_key.blank?

      size = File.size(path)
      return nil if size.zero? || size > MAX_INLINE_BYTES

      encoded = Base64.strict_encode64(File.binread(path))
      model = SettingService.get(SettingConstants::Keys::AI_GEMINI_MODEL).to_s.strip.presence || "gemini-3.8-flash"
      base_url = AppConfig::GEMINI_BASE_URL.to_s.strip.chomp("/")
      base_url = "https://generativelanguage.googleapis.com" if base_url.blank?

      uri = URI.parse("#{base_url}/v1beta/models/#{model}:generateContent?key=#{URI.encode_www_form_component(api_key)}")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = 10
      http.read_timeout = TIMEOUT_SECONDS

      request = Net::HTTP::Post.new(uri.request_uri)
      request["Content-Type"] = "application/json"
      request.body = {
        contents: [
          {
            role: "user",
            parts: [
              { text: OCR_PROMPT },
              { inlineData: { mimeType: mime_type, data: encoded } }
            ]
          }
        ],
        generationConfig: { temperature: 0.1 }
      }.to_json

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      response = http.request(request)
      latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      unless response.code == "200"
        if user.present?
          Ai::RunService.record_direct_run!(
            user: user,
            feature: AiConstants::RunFeature::OCR,
            provider: AiConstants::Provider::GEMINI,
            model: model,
            status: AiConstants::RunStatus::FAILED,
            latency_ms: latency_ms,
            error: "HTTP #{response.code}",
            metadata: metadata
          )
        end
        return nil
      end

      body = JSON.parse(response.body)
      parts = body.dig("candidates", 0, "content", "parts")
      text = Array(parts).filter_map { |p| p["text"] if p.is_a?(Hash) }.join("\n").strip
      if user.present?
        Ai::RunService.record_direct_run!(
          user: user,
          feature: AiConstants::RunFeature::OCR,
          provider: AiConstants::Provider::GEMINI,
          model: model,
          status: text.present? ? AiConstants::RunStatus::COMPLETED : AiConstants::RunStatus::FAILED,
          output_chars: text.length,
          usage: body["usageMetadata"],
          latency_ms: latency_ms,
          error: text.blank? ? "empty ocr output" : nil,
          metadata: metadata
        )
      end
      return nil if text.blank?

      text.truncate(DocumentExtractionService::MAX_CHARS, omission: "…")
    rescue StandardError => e
      Rails.logger.warn("#{LOG_PREFIX} failed for .#{extension}: #{e.message}")
      nil
    end
  end
end
