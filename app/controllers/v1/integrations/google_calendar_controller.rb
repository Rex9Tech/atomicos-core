# app/controllers/v1/integrations/google_calendar_controller.rb
#
# The app-facing surface of the server-side Google Calendar connection:
# status, the OAuth kick-off URL, upcoming events, event creation, reminder
# preferences and disconnect. The OAuth return itself is a public endpoint
# (Integrations::GoogleCalendarCallbacksController).
class V1::Integrations::GoogleCalendarController < V1::ApplicationController
  before_action :ensure_api_configured, only: %i[authorize]
  before_action :ensure_connection, only: %i[events create_event update_preferences]

  # GET /v1/integrations/google_calendar
  def show
    render_json_response(
      status_code: 200,
      message: calendar_message(MessageService::Calendar::CONNECTION_FETCHED),
      data: connection_payload(current_user.google_calendar_connection)
    )
  end

  # GET /v1/integrations/google_calendar/authorize?scheme=atomicos
  def authorize
    render_json_response(
      status_code: 200,
      message: calendar_message(MessageService::Calendar::CONNECTION_FETCHED),
      data: {
        url: Google::OauthClient.authorize_url(state: oauth_state),
        redirect_uri: Google::OauthClient.redirect_uri
      }
    )
  end

  # GET /v1/integrations/google_calendar/events?from=&to=
  def events
    from = parse_time(params[:from]) || Time.current
    to = parse_time(params[:to]) || 48.hours.from_now

    render_json_response(
      status_code: 200,
      message: calendar_message(MessageService::Calendar::EVENTS_FETCHED),
      data: {
        events: Google::CalendarClient.new(@connection).list_events(
          time_min: from,
          time_max: to
        )
      }
    )
  rescue Google::CalendarClient::AuthError
    render_reconnect_required
  end

  # POST /v1/integrations/google_calendar/events
  def create_event
    summary = params[:summary].to_s.strip
    starts_at = parse_time(params[:start])
    return render_unprocessable(MessageService::Calendar::TITLE_REQUIRED) if summary.blank?
    return render_unprocessable(MessageService::Calendar::START_REQUIRED) if starts_at.nil?

    ends_at = parse_time(params[:end]) || starts_at + 30.minutes
    event = Google::CalendarClient.new(@connection).insert_event(
      summary: summary,
      starts_at: starts_at,
      ends_at: ends_at,
      description: params[:description],
      reminder_minutes: @connection.alert_lead_minutes
    )

    render_json_response(
      status_code: 201,
      message: calendar_message(MessageService::Calendar::EVENT_CREATED),
      data: { event: event }
    )
  rescue Google::CalendarClient::AuthError
    render_reconnect_required
  end

  # PATCH /v1/integrations/google_calendar/preferences
  def update_preferences
    attributes = {}
    unless params[:alerts_enabled].nil?
      attributes[:alerts_enabled] =
        ActiveModel::Type::Boolean.new.cast(params[:alerts_enabled])
    end
    if params[:alert_lead_minutes].present?
      attributes[:alert_lead_minutes] = params[:alert_lead_minutes].to_i.clamp(1, 1440)
    end
    @connection.update!(attributes)
    Calendar::SyncGoogleEventsJob.perform_later(@connection.id) if @connection.alerts_enabled?

    render_json_response(
      status_code: 200,
      message: calendar_message(MessageService::Calendar::CONNECTION_UPDATED),
      data: connection_payload(@connection)
    )
  end

  # DELETE /v1/integrations/google_calendar
  def destroy
    connection = current_user.google_calendar_connection
    stop_watch_channel(connection)
    revoke_google_token(connection)
    connection&.destroy!

    render_json_response(
      status_code: 200,
      message: calendar_message(MessageService::Calendar::CONNECTION_DELETED)
    )
  end

  private

  def ensure_api_configured
    return if Google::OauthClient.configured?

    render_json_response(
      status_code: 422,
      message: calendar_message(MessageService::Calendar::NOT_CONFIGURED),
      error: I18n.t(MessageService::Calendar::NOT_CONFIGURED)
    )
  end

  def ensure_connection
    @connection = current_user.google_calendar_connection
    return if @connection&.authorized?

    render_reconnect_required
  end

  def render_reconnect_required
    render_json_response(
      status_code: 422,
      message: calendar_message(MessageService::Calendar::RECONNECT_REQUIRED),
      error: I18n.t(MessageService::Calendar::RECONNECT_REQUIRED),
      meta: { reconnect_required: true }
    )
  end

  def render_unprocessable(message_key)
    render_json_response(
      status_code: 422,
      message: calendar_message(message_key),
      error: I18n.t(message_key)
    )
  end

  def connection_payload(connection)
    {
      connected: connection&.authorized? || false,
      configured: Google::OauthClient.configured?,
      email: connection&.google_email,
      alerts_enabled: connection ? connection.alerts_enabled : true,
      alert_lead_minutes: connection&.alert_lead_minutes || 10,
      connected_at: connection&.connected_at&.iso8601
    }
  end

  def oauth_state
    scheme = params[:scheme].to_s[/\A[a-z0-9-]{3,30}\z/]
    Rails.application.message_verifier(:google_calendar_oauth).generate(
      { "user_id" => current_user.id, "scheme" => scheme || AppConfig::APP_DEEP_LINK_SCHEME },
      expires_in: 30.minutes
    )
  end

  def parse_time(value)
    return value if value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone)
    return nil if value.blank?

    Time.zone.parse(value.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  def stop_watch_channel(connection)
    return if connection&.watch_channel_id.blank? || connection.watch_resource_id.blank?

    Google::CalendarClient.new(connection).stop_watch(
      channel_id: connection.watch_channel_id,
      resource_id: connection.watch_resource_id
    )
  end

  def revoke_google_token(connection)
    return if connection&.refresh_token.blank?

    RestClient::Request.execute(
      method: :post,
      url: Google::OauthClient::REVOKE_URL,
      payload: URI.encode_www_form(token: connection.refresh_token),
      timeout: 10,
      open_timeout: 10
    )
  rescue StandardError => e
    Rails.logger.warn("[GoogleCalendar] token revoke failed: #{e.message}")
  end

  def calendar_message(key)
    I18n.t(key)
  end
end
