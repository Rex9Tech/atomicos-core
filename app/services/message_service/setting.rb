# frozen_string_literal: true

# app/services/message_service/setting.rb
module MessageService
  class Setting < Base
    FETCHED                   = "setting.fetched".freeze
    UPDATED                   = "setting.updated".freeze
    RESET                     = "setting.reset".freeze
    SYNCED                    = "setting.synced".freeze
    NOT_FOUND                 = "setting.not_found".freeze
    UPDATE_FAILED             = "setting.update_failed".freeze
    PREFERENCES_FETCHED       = "setting.preferences_fetched".freeze
    PREFERENCES_UPDATED       = "setting.preferences_updated".freeze
    PREFERENCES_UPDATE_FAILED = "setting.preferences_update_failed".freeze
  end
end
