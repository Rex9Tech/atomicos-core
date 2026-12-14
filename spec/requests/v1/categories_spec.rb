# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1::Categories", type: :request do
  let(:user) { create(:user) }
  let(:token) { jwt_for(user) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_permissions(user, "categories", :read, :create, :update, :delete)
  end

  it "lists, creates, updates, and discards user categories" do
    post "/v1/categories", params: { category: { name: "Engineering", position: 1 } }, headers: headers
    expect(response).to have_http_status(:created)
    cat_id = response_data.dig("category", "id") || response_data.dig("category", "data", "id")

    get "/v1/categories", headers: headers
    expect(response).to have_http_status(:ok)
    names = response_data.map { |row| row.dig("attributes", "name") || row["name"] }
    expect(names).to include("Engineering")
    eng_row = response_data.find { |row| row.dig("attributes", "name") == "Engineering" }
    expect(eng_row.dig("attributes", "rooms_count")).to eq(0)
    expect(eng_row.dig("attributes", "is_general")).to be(false)

    get "/v1/categories", params: { search: "Eng" }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(response_data.size).to eq(1)

    put "/v1/categories/#{cat_id}", params: { category: { name: "Core Engineering" } }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(Category.find(cat_id).name).to eq("Core Engineering")

    delete "/v1/categories/#{cat_id}", headers: headers
    expect(response).to have_http_status(:ok)
    expect(Category.kept.find_by(id: cat_id)).to be_nil
  end
end
