# frozen_string_literal: true

require "rails_helper"
require "base64"

RSpec.describe "Admin HTTP Basic Authentication", type: :request do
  let(:super_admin) do
    create(:user, :super_admin, username: "rex_root", password: "Password123!", password_confirmation: "Password123!")
  end
  let(:regular_user) do
    create(:user, username: "normal_user", password: "Password123!", password_confirmation: "Password123!")
  end
  let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

  def basic_headers(username, password)
    encoded = Base64.strict_encode64("#{username}:#{password}")
    { "HTTP_AUTHORIZATION" => "Basic #{encoded}" }
  end

  before do
    allow(Rails).to receive(:cache).and_return(memory_store)
  end

  it "challenges unauthenticated requests across Administrate and mounted SolidWebUi engines with 401" do
    %w[/admin/users /admin/queue /admin/cache /admin/cable].each do |path|
      get path
      expect(response).to have_http_status(:unauthorized), "Expected 401 for #{path}, got #{response.status}"
      expect(response.headers["WWW-Authenticate"]).to include("Basic realm=\"Admin Area\"")
    end
  end

  it "grants access on super_admin username and password" do
    get "/admin/users", headers: basic_headers(super_admin.username, "Password123!")
    expect(response).to have_http_status(:ok)
  end

  it "rejects non-super-admin users and email logins with 401" do
    get "/admin/users", headers: basic_headers(regular_user.username, "Password123!")
    expect(response).to have_http_status(:unauthorized)

    get "/admin/users", headers: basic_headers(super_admin.email, "Password123!")
    expect(response).to have_http_status(:unauthorized)
  end

  it "does not expose /admin/signin or /admin/signout routes" do
    get "/admin/signin"
    expect(response).to have_http_status(:not_found)

    get "/admin/signout"
    expect(response).to have_http_status(:not_found)
  end
end
