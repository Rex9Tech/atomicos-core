# frozen_string_literal: true

require "rails_helper"

RSpec.describe PlatformSession, type: :controller do
  controller(ApplicationController) do
    include PlatformSession
    skip_before_action :authenticate_user!
    skip_before_action :enforce_active_platform_session!

    def index
      render json: { platform: platform_session }
    end
  end

  it "resolves platform from X-Platform header, mobile alias, query param, and default web fallback" do
    request.headers[AuthConstants::Headers::PLATFORM] = "iOS"
    get :index
    expect(JSON.parse(response.body)["platform"]).to eq(AuthConstants::Platform::IOS)

    request.headers[AuthConstants::Headers::PLATFORM] = "mobile"
    get :index
    expect(JSON.parse(response.body)["platform"]).to eq(AuthConstants::Platform::ANDROID)

    request.headers[AuthConstants::Headers::PLATFORM] = nil
    get :index, params: { platform: "android" }
    expect(JSON.parse(response.body)["platform"]).to eq(AuthConstants::Platform::ANDROID)

    get :index, params: { platform: "unknown_device" }
    expect(JSON.parse(response.body)["platform"]).to eq(AuthConstants::Platform::WEB)
  end
end
