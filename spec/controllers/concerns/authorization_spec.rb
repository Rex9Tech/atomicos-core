# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authorization, type: :controller do
  controller(ApplicationController) do
    include Authorization
    skip_before_action :authenticate_user!
    skip_before_action :enforce_active_platform_session!

    attr_accessor :fake_user

    def current_user
      @fake_user
    end

    def index
      render json: { status: { code: 200, message: "ok" } }
    end

    def create_item
      render json: { status: { code: 200, message: "created" } }
    end

    def update_item
      render json: { status: { code: 200, message: "updated" } }
    end

    def destroy_item
      render json: { status: { code: 200, message: "deleted" } }
    end

    def check_admin
      return if perform_admin_check

      render json: { status: { code: 200, message: "admin_ok" } }
    end

    def perform_admin_check
      admin_required!
      performed?
    end

    def check_super_admin
      super_admin_required!
      return if performed?

      render json: { status: { code: 200, message: "super_ok" } }
    end
  end

  before do
    routes.draw do
      get "anonymous/index" => "anonymous#index"
      post "anonymous/create_item" => "anonymous#create_item"
      put "anonymous/update_item" => "anonymous#update_item"
      delete "anonymous/destroy_item" => "anonymous#destroy_item"
      get "anonymous/check_admin" => "anonymous#check_admin"
      get "anonymous/check_super_admin" => "anonymous#check_super_admin"
    end
  end

  after do
    Rails.application.reload_routes!
  end

  describe "#permission_action" do
    it "maps Law C3 and RESTful action prefixes to CRUD symbols" do
      {
        "create" => :create,
        "create_prep_brief" => :create,
        "new" => :create,
        "index" => :read,
        "show" => :read,
        "read" => :read,
        "read_recap" => :read,
        "custom_action" => :read,
        "update" => :update,
        "update_reminder" => :update,
        "edit" => :update,
        "destroy" => :delete,
        "destroy_share" => :delete,
        "discard" => :delete,
        "discard_batch" => :delete,
        "undiscard" => :delete,
        "undiscard_batch" => :delete
      }.each do |action_name, expected|
        allow(controller).to receive(:action_name).and_return(action_name)
        expect(controller.permission_action).to eq(expected), "Expected #{action_name} -> #{expected}"
      end
    end
  end

  describe "#authorization_required? and #admin_api_controller?" do
    let(:user) { create(:user) }

    it "disables authorization when current_user is nil or path starts with auth/" do
      controller.fake_user = nil
      expect(controller.authorization_required?).to be(false)

      controller.fake_user = user
      allow(controller).to receive(:controller_path).and_return("auth/sessions")
      expect(controller.authorization_required?).to be(false)

      allow(controller).to receive(:controller_path).and_return("v1/atoms")
      expect(controller.authorization_required?).to be(true)
      expect(controller.admin_api_controller?).to be(false)

      allow(controller).to receive(:controller_path).and_return("v1/admin/users")
      expect(controller.admin_api_controller?).to be(true)
    end
  end

  describe "#permission_resource" do
    it "resolves composite admin resources from IamConstants::Resource::ALL or falls back to controller_name" do
      allow(controller).to receive(:controller_path).and_return("v1/admin/payment/credits")
      allow(controller).to receive(:controller_name).and_return("credits")
      expect(controller.permission_resource).to eq(IamConstants::Resource::PAYMENT_CREDITS)

      allow(controller).to receive(:controller_path).and_return("v1/custom_widgets")
      allow(controller).to receive(:controller_name).and_return("custom_widgets")
      expect(controller.permission_resource).to eq("custom_widgets")
    end
  end

  describe "#authorize_action!, #admin_required!, and #super_admin_required!" do
    let(:member) { create(:user) }
    let(:admin) { create(:user, :admin) }
    let(:super_admin) { create(:user, :super_admin) }

    it "renders 403 when admin_api_controller? is true for a non-admin user" do
      controller.fake_user = member
      allow(controller).to receive(:admin_api_controller?).and_return(true)

      get :index

      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body).dig("status", "code")).to eq(403)
    end

    it "renders 403 when current_user lacks resource permission" do
      controller.fake_user = member
      allow(controller).to receive(:permission_resource).and_return(IamConstants::Resource::ATOMS)
      allow(member).to receive(:can?).with(:create, IamConstants::Resource::ATOMS, admin_scope: false).and_return(false)

      post :create_item

      expect(response).to have_http_status(:forbidden)
    end

    it "allows action when current_user holds the mapped permission" do
      controller.fake_user = member
      allow(controller).to receive(:permission_resource).and_return(IamConstants::Resource::ATOMS)
      allow(member).to receive(:can?).with(:update, IamConstants::Resource::ATOMS, admin_scope: false).and_return(true)

      put :update_item

      expect(response).to have_http_status(:ok)
    end

    it "enforces super_admin_required!" do
      controller.fake_user = admin
      get :check_super_admin
      expect(response).to have_http_status(:forbidden)

      controller.fake_user = super_admin
      get :check_super_admin
      expect(response).to have_http_status(:ok)
    end
  end
end
