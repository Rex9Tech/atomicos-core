# app/services/google/calendar_client.rb

require "json"
require "rest-client"

# Thin Google Calendar API v3 client bound to one user's connection. Access
# tokens are refreshed just-in-time from the stored refresh token; a 401
# triggers one silent refresh + retry before raising AuthError.
module Google
  class CalendarClient
    BASE_URL = "https://www.googleapis.com/calendar/v3".freeze
    TIMEOUT = 20

    class AuthError < StandardError; end

    def initialize(connection)
      @connection = connection
    end

    # Normalized upcoming meetings:
    # [{ "id", "title", "start", "end", "all_day", "link" }].
    def list_events(time_min:, time_max:, max_results: 50)
      body = get(
        "/calendars/primary/events",
        timeMin: iso8601(time_min),
        timeMax: iso8601(time_max),
        singleEvents: "true",
        orderBy: "startTime",
        maxResults: max_results
      )

      Array(body["items"]).filter_map do |item|
        next if item["status"] == "cancelled"

        start_info = item["start"] || {}
        end_info = item["end"] || {}
        start_value = start_info["dateTime"] || start_info["date"]
        next if start_value.blank?

        {
          "id" => item["id"],
          "title" => item["summary"].to_s,
          "start" => start_value,
          "end" => end_info["dateTime"] || end_info["date"],
          "all_day" => start_info["date"].present?,
          "link" => item["htmlLink"]
        }
      end
    end

    # Creates an event on the primary calendar; returns the created item.
    def insert_event(summary:, starts_at:, ends_at:, description: nil, reminder_minutes: nil)
      body = {
        summary: summary,
        start: { dateTime: iso8601(starts_at), timeZone: AppConfig::SERVER_TIMEZONE },
        end: { dateTime: iso8601(ends_at), timeZone: AppConfig::SERVER_TIMEZONE }
      }
      body[:description] = description if description.present?
      if reminder_minutes.present?
        body[:reminders] = {
          useDefault: false,
          overrides: [ { method: "popup", minutes: reminder_minutes.to_i } ]
        }
      end

      post("/calendars/primary/events", body)
    end

    private

    def get(path, params)
      request(:get, path, params: params)
    end

    def post(path, payload)
      request(:post, path, payload: payload)
    end

    def request(method, path, params: nil, payload: nil, retried: false)
      headers = {
        Authorization: "Bearer #{fresh_access_token}",
        accept: :json,
        content_type: :json
      }
      headers[:params] = params if params

      args = {
        method: method,
        url: "#{BASE_URL}#{path}",
        headers: headers,
        timeout: TIMEOUT,
        open_timeout: TIMEOUT
      }
      args[:payload] = payload.to_json if payload

      response = RestClient::Request.execute(**args)
      JSON.parse(response.body)
    rescue RestClient::Unauthorized => e
      # The access token may have expired between refreshes — one silent
      # refresh + retry, then surface the reconnect.
      if !retried
        refresh_tokens!
        return request(method, path, params: params, payload: payload, retried: true)
      end
      raise AuthError, e.message
    rescue RestClient::Forbidden => e
      raise AuthError, e.message
    end

    def fresh_access_token
      refresh_tokens! if @connection.expired? || @connection.access_token.blank?
      raise AuthError, "no access token" if @connection.access_token.blank?

      @connection.access_token
    end

    def refresh_tokens!
      tokens = Google::OauthClient.refresh(@connection.refresh_token)
      if tokens.blank? || tokens["access_token"].blank?
        raise AuthError, "google token refresh failed"
      end

      @connection.update!(
        access_token: tokens["access_token"],
        expires_at: Time.current + tokens["expires_in"].to_i.seconds
      )
    end

    def iso8601(value)
      value.respond_to?(:iso8601) ? value.iso8601 : value.to_s
    end
  end
end
