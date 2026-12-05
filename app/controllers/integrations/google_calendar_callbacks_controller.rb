# app/controllers/integrations/google_calendar_callbacks_controller.rb
#
# Public OAuth return endpoint (Google redirects here — no API auth).
# Verifies the signed state, exchanges the code for tokens, stores the
# connection, then bounces back to the app's custom scheme (or shows a
# plain close-me page for browser-only flows).
class Integrations::GoogleCalendarCallbacksController < ActionController::API
  def show
    state = verified_state
    if state.nil?
      render plain: "This connection link expired. Please try again from the app.",
             status: :bad_request
      return
    end

    if params[:error].present?
      redirect_to_result(state, status: "denied")
      return
    end

    tokens = Google::OauthClient.exchange_code(params[:code].to_s)
    if tokens.blank? || tokens["access_token"].blank?
      redirect_to_result(state, status: "failed")
      return
    end

    user = User.find_by(id: state["user_id"])
    if user.nil?
      render plain: "Unknown account. Please try again from the app.",
             status: :bad_request
      return
    end

    info = Google::OauthClient.userinfo(tokens["access_token"]) || {}
    connection = user.google_calendar_connection || user.build_google_calendar_connection
    connection.update!(
      google_email: info["email"].presence || connection.google_email,
      access_token: tokens["access_token"],
      refresh_token: tokens["refresh_token"].presence || connection.refresh_token,
      expires_at: Time.current + tokens["expires_in"].to_i.seconds,
      scope: tokens["scope"].presence,
      connected_at: Time.current
    )

    Calendar::RegisterWatchJob.perform_later(connection.id)
    Calendar::SyncGoogleEventsJob.perform_later(connection.id)

    redirect_to_result(state, status: "ok", email: connection.google_email)
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.warn("[GoogleCalendar] callback store failed: #{e.message}")
    redirect_to_result(state, status: "failed")
  end

  private

  def verifier
    Rails.application.message_verifier(:google_calendar_oauth)
  end

  def verified_state
    verifier.verify(params[:state].to_s)
  rescue ActiveSupport::MessageVerifier::InvalidSignature
    nil
  end

  def redirect_to_result(state, status:, email: nil)
    scheme = state["scheme"].to_s
    if scheme.blank?
      render plain: "Google Calendar connected. You can close this tab and return to the app.",
             status: :ok
      return
    end

    query = { status: status }
    query[:email] = email if email.present?
    redirect_to "#{scheme}://calendar-connected?#{query.to_query}",
                allow_other_host: true
  end
end
