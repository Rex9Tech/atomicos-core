# frozen_string_literal: true

require "rails_helper"

RSpec.describe "V1::Admin::Payment::UserCouponsController", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:token) { jwt_for(admin) }
  let(:headers) { authorization_headers(token) }

  before do
    allow(CacheService).to receive(:read).and_return(token)
    allow(CacheService).to receive(:write)
    grant_admin_permissions(admin, IamConstants::Resource::PAYMENT_USER_COUPONS, :read)
  end

  it "enforces authentication and admin permission boundaries" do
    get "/v1/admin/payment/user_coupons"
    expect(response).to have_http_status(:unauthorized)

    member = create(:user)
    member_token = jwt_for(member)
    allow(CacheService).to receive(:read).and_return(member_token)
    get "/v1/admin/payment/user_coupons", headers: authorization_headers(member_token)
    expect(response).to have_http_status(:forbidden)

    other_admin = create(:user, :admin)
    other_token = jwt_for(other_admin)
    allow(CacheService).to receive(:read).and_return(other_token)
    get "/v1/admin/payment/user_coupons", headers: authorization_headers(other_token)
    expect(response).to have_http_status(:forbidden)
  end

  it "lists, filters, searches, and shows user coupon redemptions" do
    customer = create(:user, username: "coupon_buyer", email: "coupon_buyer@example.com")
    product = create(:payment_product, name: "Pro Annual")
    coupon = create(:payment_coupon, code: "PRO500")
    redemption = create(:payment_user_coupon, user: customer, product: product, coupon: coupon, payment_type: :purchase)
    create(:payment_user_coupon)

    get "/v1/admin/payment/user_coupons",
        params: { coupon_id: coupon.id, user_id: customer.id, product_id: product.id, payment_type: "purchase", search: "PRO500" },
        headers: headers

    expect(response).to have_http_status(:ok)
    expect(response_data.map { |r| r["id"] }).to eq([ redemption.id ])

    get "/v1/admin/payment/user_coupons/#{redemption.id}", headers: headers
    expect(response).to have_http_status(:ok)
    expect(response_data.dig("attributes", "coupon_code")).to eq("PRO500")
    expect(response_data.dig("attributes", "product_name")).to eq("Pro Annual")
  end
end
