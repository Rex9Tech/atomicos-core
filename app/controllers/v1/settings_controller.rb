# frozen_string_literal: true

# app/controllers/v1/settings_controller.rb
#
# Public non-sensitive app settings consumed by the web landing page
# (e.g. new-user free credits promotion and store download URLs).
class V1::SettingsController < V1::ApplicationController
  skip_before_action :authenticate_user!, only: %i[public_settings]
  skip_before_action :enforce_active_platform_session!, only: %i[public_settings]

  # GET /v1/settings/public
  def public_settings
    render_json_response(
      status_code: 200,
      message: "Settings fetched",
      data: AppSetting.current.public_payload
    )
  end
end
