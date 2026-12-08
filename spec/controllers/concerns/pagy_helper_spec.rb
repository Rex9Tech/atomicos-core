# frozen_string_literal: true

require "rails_helper"

RSpec.describe PagyHelper, type: :controller do
  controller(ApplicationController) do
    include PagyHelper
    skip_before_action :authenticate_user!
    skip_before_action :enforce_active_platform_session!

    def index
      pagy, records = pagy(:offset, User.order(:email))
      render json: {
        ids: records.map(&:id),
        count: pagy.count,
        limit: pagy.limit,
        page: pagy.page
      }
    end
  end

  it "returns all records in a single page when page and limit are omitted" do
    users = Array.new(3) { |idx| create(:user, email: "pagy#{idx}@example.com") }

    get :index

    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body["ids"]).to include(*users.map(&:id))
    expect(body["limit"]).to eq(User.count)
    expect(body["page"]).to eq(1)
  end

  it "handles empty scopes gracefully with limit at least 1" do
    User.delete_all

    get :index

    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body["ids"]).to eq([])
    expect(body["limit"]).to eq(1)
  end

  it "paginates when explicit page and limit params are supplied" do
    4.times { |idx| create(:user, email: "p#{idx}@example.com") }

    get :index, params: { page: 2, limit: 2 }

    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body["ids"].size).to eq(2)
    expect(body["page"]).to eq(2)
    expect(body["limit"]).to eq(2)
  end
end
