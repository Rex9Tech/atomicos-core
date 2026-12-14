# frozen_string_literal: true

require "erb"

# app/controllers/payment_returns_controller.rb
# Public HTTPS return target for native mobile Stripe Checkout (SFSafariViewController /
# Chrome Custom Tabs). Bounces cleanly back into the app via its registered URL scheme.
class PaymentReturnsController < ActionController::API
  SESSION_ID_FORMAT = /\A[a-zA-Z0-9_-]{1,200}\z/

  def show
    status = return_params[:status].to_s == "success" ? "success" : "cancel"
    raw_session_id = return_params[:session_id].to_s.strip
    session_id = SESSION_ID_FORMAT.match?(raw_session_id) ? raw_session_id : nil

    query = { status: status }
    query[:session_id] = session_id if session_id.present?

    deep_link = "#{AppConfig::APP_DEEP_LINK_SCHEME}://payment?#{query.to_query}"

    response.headers["Cache-Control"] = "no-store"
    render html: build_return_html(status: status, deep_link: deep_link).html_safe,
           layout: false,
           content_type: "text/html; charset=utf-8"
  end

  private

  def return_params
    params.permit(:status, :session_id)
  end

  def build_return_html(status:, deep_link:)
    escaped_link = ERB::Util.html_escape(deep_link)
    escaped_brand = ERB::Util.html_escape(AppConfig::APP_NAME.presence || "AtomicOS")
    headline = status == "success" ? "Payment confirmed - returning to #{escaped_brand}..." : "Checkout canceled - returning to #{escaped_brand}..."
    subtitle = status == "success" ? "Tap the button below if the app does not open automatically." : "Your payment was not charged. Tap below to return to the app."

    <<~HTML
      <!doctype html>
      <html lang="en">
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="refresh" content="0;url=#{escaped_link}">
        <title>#{escaped_brand} Checkout</title>
        <style>
          body {
            margin: 0;
            min-height: 100vh;
            display: flex;
            align-items: center;
            justify-content: center;
            padding: 24px;
            background: #181D25;
            color: #F4F7FA;
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
          }
          .card {
            width: 100%;
            max-width: 400px;
            background: #1E242E;
            border: 1px solid rgba(255, 255, 255, 0.08);
            border-radius: 20px;
            padding: 28px 24px;
            text-align: center;
            box-shadow: 0 20px 50px rgba(0, 0, 0, 0.45);
          }
          h1 {
            margin: 0 0 10px;
            font-size: 18px;
            font-weight: 700;
            line-height: 1.4;
          }
          p {
            margin: 0 0 22px;
            font-size: 14px;
            line-height: 1.5;
            color: #9CA8B8;
          }
          a.btn {
            display: inline-block;
            width: 100%;
            box-sizing: border-box;
            padding: 13px 18px;
            border-radius: 12px;
            background: #22C55E;
            color: #0B1410;
            font-weight: 700;
            font-size: 15px;
            text-decoration: none;
          }
        </style>
      </head>
      <body>
        <main class="card">
          <h1>#{headline}</h1>
          <p>#{subtitle}</p>
          <a class="btn" href="#{escaped_link}">Return to #{escaped_brand}</a>
        </main>
        <script>
          window.location.replace(#{deep_link.to_json});
        </script>
      </body>
      </html>
    HTML
  end
end
