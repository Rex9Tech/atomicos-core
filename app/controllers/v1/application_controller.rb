# app/controllers/v1/application_controller.rb

class V1::ApplicationController < ::ApplicationController
  protected

  def request_locale
    (request.headers[AuthConstants::Headers::LOCALE].presence ||
      request.headers[AuthConstants::Headers::ACCEPT_LANGUAGE].presence ||
      I18n.locale).to_s
  end
end
