# frozen_string_literal: true

require "rails_helper"

RSpec.describe CustomFailure do
  def build_failure(action:, message: nil)
    app = described_class.new
    env = Rack::MockRequest.env_for("/v1/users/current", "warden.options" => { action: action, message: message })
    app.request = ActionDispatch::Request.new(env)
    app.response = ActionDispatch::Response.new
    allow(app).to receive(:i18n_message).and_return("Translated failure")
    app
  end

  it "renders JSON 401 for unauthenticated requests" do
    app = build_failure(action: "unauthenticated", message: "Authentication required")
    app.respond

    expect(app.status).to eq(401)
    expect(app.content_type).to include("application/json")
    expect(JSON.parse(app.response.body)).to eq(
      "status" => { "code" => 401, "message" => "Authentication required", "error" => "Translated failure" }
    )
  end

  it "maps invalid -> 422, timeout -> 440, and unknown -> 400" do
    expect(tap_status("invalid")).to eq(422)
    expect(tap_status("timeout")).to eq(440)
    expect(tap_status("other")).to eq(400)
  end

  def tap_status(action)
    app = build_failure(action: action)
    app.respond
    app.status
  end
end
