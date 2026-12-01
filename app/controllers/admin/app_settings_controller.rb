# frozen_string_literal: true

module Admin
  class AppSettingsController < Admin::ApplicationController
    # Ensure the singleton AppSetting row exists when visiting Core Admin.
    def index
      AppSetting.current
      super
    end
  end
end
