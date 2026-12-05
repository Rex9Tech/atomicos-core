# frozen_string_literal: true

module Ai
  module Providers
    class OpenRouter < Base
      protected

      def provider_name
        "OpenRouter"
      end

      def api_key
        AppConfig::OPENROUTER_API_KEY
      end

      def base_url
        "#{AppConfig::OPENROUTER_BASE_URL.to_s.chomp('/')}/v1"
      end

      def default_model
        AppConfig::OPENROUTER_MODEL
      end
    end
  end
end
