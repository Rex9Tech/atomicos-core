# frozen_string_literal: true

# app/controllers/v1/settings_controller.rb
#
# Public runtime settings (/v1/settings/public) plus authenticated per-user
# reminder preferences (/v1/settings/preferences).
class V1::SettingsController < V1::ApplicationController
  skip_before_action :authenticate_user!, only: %i[read_public]
  skip_before_action :enforce_active_platform_session!, only: %i[read_public]
  skip_before_action :authorize_action!, only: %i[read_public]

  # GET /v1/settings/public
  def read_public
    render_json_response(
      status_code: 200,
      message: MessageService::Setting.t(MessageService::Setting::FETCHED),
      data: SettingService.public_map
    )
  end

  # GET /v1/settings/preferences
  def read_preferences
    render_json_response(
      status_code: 200,
      message: MessageService::Setting.t(MessageService::Setting::PREFERENCES_FETCHED),
      data: current_user.preferences.to_h
    )
  end

  # PUT /v1/settings/preferences
  def update_preferences
    permitted = preferences_params
    prefs = current_user.preferences

    unless permitted[:alerts_enabled].nil?
      prefs.alerts_enabled = ActiveModel::Type::Boolean.new.cast(permitted[:alerts_enabled])
    end
    if permitted[:alert_lead_minutes].present?
      prefs.alert_lead_minutes = permitted[:alert_lead_minutes].to_i.clamp(
        User::Preferences::MIN_LEAD_MINUTES,
        User::Preferences::MAX_LEAD_MINUTES
      )
    end
    if permitted[:locale].present?
      prefs.locale = LocaleService.normalize(permitted[:locale])
    end

    if current_user.save
      render_json_response(
        status_code: 200,
        message: MessageService::Setting.t(MessageService::Setting::PREFERENCES_UPDATED),
        data: current_user.preferences.to_h
      )
    else
      render_json_response(
        status_code: 422,
        message: MessageService::Setting.t(MessageService::Setting::PREFERENCES_UPDATE_FAILED),
        error: current_user.errors.full_messages.to_sentence
      )
    end
  end

  private

  def permission_resource_name
    IamConstants::Resource::USERS
  end

  def preferences_params
    params.permit(:alerts_enabled, :alert_lead_minutes, :locale)
  end
end
