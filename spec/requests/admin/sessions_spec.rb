# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::SessionsController", type: :request do
  let(:super_admin) do
    create(:user, :super_admin, username: "rex_root", password: "Password123!", password_confirmation: "Password123!")
  end
  let(:regular_user) do
    create(:user, username: "normal_user", password: "Password123!", password_confirmation: "Password123!")
  end
  let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

  before do
    allow(Rails).to receive(:cache).and_return(memory_store)
  end

  describe "GET /admin/signin" do
    it "renders the sign-in page when logged out" do
      get "/admin/signin"
      expect(response).to have_http_status(:ok)
    end

    it "redirects already signed-in super_admin to admin_root_path" do
      post "/admin/signin", params: { username: super_admin.username, password: "Password123!" }
      expect(response).to redirect_to(admin_root_path)

      get "/admin/signin"
      expect(response).to redirect_to(admin_root_path)
    end
  end

  describe "POST /admin/signin" do
    it "authenticates super_admin by username and stores admin session keys" do
      post "/admin/signin", params: { username: super_admin.username.upcase, password: "Password123!" }

      expect(response).to redirect_to(admin_root_path)
      expect(session[:admin_user_id]).to eq(super_admin.id)
      expect(session[:admin_last_seen]).to be_present
    end

    it "rejects invalid password, email login, and non-super-admin accounts with 422" do
      post "/admin/signin", params: { username: super_admin.username, password: "WrongPassword" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Invalid username or password.")

      post "/admin/signin", params: { username: super_admin.email, password: "Password123!" }
      expect(response).to have_http_status(:unprocessable_content)

      post "/admin/signin", params: { username: regular_user.username, password: "Password123!" }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "shows cooldown message when PasswordService enters lockout" do
      limiter = instance_double(PasswordService, allowed?: false, cooldown_remaining: 42)
      allow(PasswordService).to receive(:new).with(super_admin.id).and_return(limiter)

      post "/admin/signin", params: { username: super_admin.username, password: "Password123!" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Too many attempts. Try again in 42 seconds.")
    end
  end

  describe "GET /admin/signout" do
    it "clears admin session and redirects to admin_signin_path" do
      post "/admin/signin", params: { username: super_admin.username, password: "Password123!" }
      expect(session[:admin_user_id]).to eq(super_admin.id)

      get "/admin/signout"

      expect(response).to redirect_to(admin_signin_path)
      expect(session[:admin_user_id]).to be_nil
    end
  end
end
