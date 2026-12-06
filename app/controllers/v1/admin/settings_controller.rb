# frozen_string_literal: true

# app/controllers/v1/admin/settings_controller.rb
#
# Dedicated admin management for singleton application-wide configuration
# (free signup credits, feedback rewards, MyanMyanPay toggle, store links).
class V1::Admin::SettingsController < V1::ApplicationController
  # GET /v1/admin/settings
  def show
    render_json_response(
      status_code: 200,
      message: "Settings fetched",
      data: AppSetting.current.admin_payload
    )
  end

  # PUT /v1/admin/settings
  def update
    setting = AppSetting.current

    if setting.update(settings_params)
      render_json_response(
        status_code: 200,
        message: "Settings updated",
        data: setting.admin_payload
      )
    else
      render_json_response(
        status_code: 422,
        message: "Failed to update settings",
        error: setting.errors.full_messages.join(", ")
      )
    end
  end

  private

  def settings_params
    params.permit(
      :free_credits_enabled,
      :free_credits_amount,
      :feedback_reward_enabled,
      :feedback_reward_credits,
      :credits_per_usd,
      :subscription_credits_rollover,
      :myanmyanpay_enabled,
      :ios_store_url,
      :android_store_url
    )
  end

  def permission_resource_name
    IamConstants::Resource::SETTINGS
  end
end
