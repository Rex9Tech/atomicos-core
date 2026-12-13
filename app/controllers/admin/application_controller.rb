# All Administrate controllers inherit from this controller.
#
# Access is restricted strictly to super_admin accounts via HTTP Basic Auth,
# backed by AdminAuthService (username-only, PasswordService cooldowns, and IP lockouts).
module Admin
  class ApplicationController < Administrate::ApplicationController
    before_action :authenticate_admin

    attr_reader :current_user

    # Overrides Administrate's default (which derives from the app module name).
    def application_title
      "AtomicOS"
    end
    helper_method :application_title

    private

    def authenticate_admin
      AdminAuthService.http_basic_authenticate(self)
    end

    # All core tables use UUID PKs - default every console to newest first.
    def default_sorting_attribute
      :created_at
    end

    def default_sorting_direction
      :desc
    end
  end
end
