# app/services/google/oauth_client.rb

require "json"
require "rest-client"

# Server-side Google OAuth for the Calendar API. The app opens
# [authorize_url]; Google returns to the core callback with a code that is
# exchanged here for access + refresh tokens. Configuration lives in
# AppConfig (GOOGLE_CALENDAR_CLIENT_ID / GOOGLE_CALENDAR_CLIENT_SECRET).
module Google
  class OauthClient
    AUTHORIZE_URL = "https://accounts.google.com/o/oauth2/v2/auth".freeze
    TOKEN_URL = "https://oauth2.googleapis.com/token".freeze
    REVOKE_URL = "https://oauth2.googleapis.com/revoke".freeze
    USERINFO_URL = "https://www.googleapis.com/oauth2/v3/userinfo".freeze
    SCOPES = [
      "openid",
      "email",
      "https://www.googleapis.com/auth/calendar.events",
      "https://www.googleapis.com/auth/calendar.readonly"
    ].freeze
    TIMEOUT = 15

    class << self
      def configured?
        AppConfig::GOOGLE_CALENDAR_CLIENT_ID.present? &&
          AppConfig::GOOGLE_CALENDAR_CLIENT_SECRET.present?
      end

      # Must match a redirect URI registered on the Google Cloud OAuth client.
      def redirect_uri
        "#{AppConfig::SERVER_BASE_URL.to_s.chomp('/')}/integrations/google_calendar/callback"
      end

      def authorize_url(state:)
        uri = URI.parse(AUTHORIZE_URL)
        uri.query = URI.encode_www_form(
          client_id: AppConfig::GOOGLE_CALENDAR_CLIENT_ID,
          redirect_uri: redirect_uri,
          response_type: "code",
          scope: SCOPES.join(" "),
          access_type: "offline",
          prompt: "consent",
          include_granted_scopes: "true",
          state: state
        )
        uri.to_s
      end

      # Code + secret → { access_token, refresh_token, expires_in, scope }.
      def exchange_code(code)
        token_request(
          grant_type: "authorization_code",
          code: code,
          redirect_uri: redirect_uri
        )
      end

      # Refresh token → a fresh access token (Google only re-issues the
      # refresh token on the first consent).
      def refresh(refresh_token)
        token_request(
          grant_type: "refresh_token",
          refresh_token: refresh_token
        )
      end

      # The connected account's identity (email).
      def userinfo(access_token)
        response = RestClient::Request.execute(
          method: :get,
          url: USERINFO_URL,
          headers: { Authorization: "Bearer #{access_token}", accept: :json },
          timeout: TIMEOUT,
          open_timeout: TIMEOUT
        )
        JSON.parse(response.body)
      rescue StandardError => e
        Rails.logger.warn("[GoogleOAuth] userinfo failed: #{e.message}")
        nil
      end

      private

      def token_request(**params)
        response = RestClient::Request.execute(
          method: :post,
          url: TOKEN_URL,
          payload: URI.encode_www_form(
            params.merge(
              client_id: AppConfig::GOOGLE_CALENDAR_CLIENT_ID,
              client_secret: AppConfig::GOOGLE_CALENDAR_CLIENT_SECRET
            )
          ),
          # rest-client does NOT auto-encode a String payload, and Google's
          # token endpoint treats a missing/non-form content-type as JSON —
          # omitting this header made every exchange fail with
          # "Invalid JSON payload received. Unexpected token. grant_type=…".
          headers: { content_type: "application/x-www-form-urlencoded" },
          timeout: TIMEOUT,
          open_timeout: TIMEOUT
        )
        JSON.parse(response.body)
      rescue StandardError => e
        detail = e.respond_to?(:http_body) ? e.http_body.to_s[0, 300] : nil
        Rails.logger.warn(
          "[GoogleOAuth] token request failed: #{e.message} | body: #{detail}"
        )
        nil
      end
    end
  end
end
