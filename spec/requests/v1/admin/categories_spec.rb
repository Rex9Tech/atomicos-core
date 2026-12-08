# frozen_string_literal: true

require "rails_helper"

# V1::Admin::CategoriesController is currently unmounted in config/routes.rb
# and intentionally retained for future Client Admin Panel category oversight,
# so we mount a scoped test route via `routes.draw` inside this controller
# spec to verify its actions, Strong Parameters, serializers, and IAM boundaries.
RSpec.describe V1::Admin::CategoriesController, type: :controller do
  include AuthHelpers

  let(:admin) { create(:user, :admin) }
  let(:token) { jwt_for(admin) }

  before do
    routes.draw do
      namespace :v1 do
        namespace :admin do
          resources :categories, only: %i[index create update destroy] do
            member do
              post :discard
              post :undiscard
            end
          end
        end
      end
    end

    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_admin_permissions(admin, IamConstants::Resource::CATEGORIES, :read, :create, :update, :delete)
    request.headers["X-Platform"] = "web"
    request.headers["Accept"] = "application/json"
  end

  after do
    Rails.application.reload_routes!
  end

  def authenticate!(target_user)
    target_token = jwt_for(target_user)
    allow(CacheService).to receive(:read).and_return(target_token)
    request.headers["Authorization"] = "Bearer #{target_token}"
  end

  def parsed_data
    JSON.parse(response.body).fetch("data", {})
  end

  describe "authorization boundaries" do
    it "rejects unauthenticated requests before reaching the action" do
      get :index
      expect(response.status).to be_in([ 400, 401 ])
    end

    it "returns 403 for non-admin users" do
      authenticate!(create(:user))
      get :index
      expect(response).to have_http_status(:forbidden)
    end

    it "returns 403 when admin lacks categories permission" do
      authenticate!(create(:user, :admin))
      get :index
      expect(response).to have_http_status(:forbidden)
    end
  end

  it "lists categories in ordered sequence with limit pagination" do
    authenticate!(admin)
    second = Category.create!(name: "Beta", position: 2)
    first = Category.create!(name: "Alpha", position: 1)

    get :index, params: { limit: 1 }

    expect(response).to have_http_status(:ok)
    expect(parsed_data.size).to eq(1)

    get :index
    expect(response).to have_http_status(:ok)
    ids = parsed_data.map { |c| c["id"] }
    expect(ids).to include(first.id, second.id)
    expect(ids.index(first.id)).to be < ids.index(second.id)
  end

  it "creates a category or returns 422 on invalid input" do
    authenticate!(admin)

    post :create, params: { category: { name: "" } }
    expect(response).to have_http_status(:unprocessable_content)

    expect do
      post :create, params: { category: { name: "Engineering", description: "Tech notes", position: 3 } }
    end.to change(Category, :count).by(1)

    expect(response).to have_http_status(:created)
    expect(parsed_data.dig("category", "name")).to eq("Engineering")
  end

  it "updates a category and returns 404 when missing" do
    authenticate!(admin)
    category = Category.create!(name: "Old Name")

    put :update, params: { id: category.id, category: { name: "" } }
    expect(response).to have_http_status(:unprocessable_content)

    put :update, params: { id: category.id, category: { name: "New Name", position: 5 } }
    expect(response).to have_http_status(:ok)
    expect(category.reload.name).to eq("New Name")

    put :update, params: { id: SecureRandom.uuid, category: { name: "Missing" } }
    expect(response).to have_http_status(:not_found)
  end

  it "soft-discards a category on destroy and returns 404 when missing" do
    authenticate!(admin)
    category = Category.create!(name: "Temporary")

    delete :destroy, params: { id: category.id }
    expect(response).to have_http_status(:ok)
    expect(category.reload.discarded?).to be(true)

    delete :destroy, params: { id: SecureRandom.uuid }
    expect(response).to have_http_status(:not_found)
  end

  it "discards and undiscards a category and returns 404 when missing" do
    authenticate!(admin)
    category = Category.create!(name: "Archiveable")

    post :discard, params: { id: category.id }
    expect(response).to have_http_status(:ok)
    expect(category.reload.discarded?).to be(true)

    post :undiscard, params: { id: category.id }
    expect(response).to have_http_status(:ok)
    expect(category.reload.discarded?).to be(false)

    post :undiscard, params: { id: SecureRandom.uuid }
    expect(response).to have_http_status(:not_found)
  end
end
