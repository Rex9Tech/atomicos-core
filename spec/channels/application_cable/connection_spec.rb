# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplicationCable::Connection, type: :channel do
  let(:user) { create(:user) }

  it "connects and identifies current_user when JWT token is valid" do
    token = jwt_for(user)

    connect "/cable?token=#{token}"

    expect(connection.current_user).to eq(user)
  end

  it "rejects connection when token is missing" do
    expect { connect "/cable" }.to have_rejected_connection
  end

  it "rejects connection when JWT decoding fails or token is expired" do
    decoder = instance_double(Warden::JWTAuth::TokenDecoder)
    allow(Warden::JWTAuth::TokenDecoder).to receive(:new).and_return(decoder)
    allow(decoder).to receive(:call).and_raise(JWT::DecodeError, "invalid")

    expect { connect "/cable?token=bad" }.to have_rejected_connection

    allow(decoder).to receive(:call).and_raise(JWT::ExpiredSignature, "expired")
    expect { connect "/cable?token=expired" }.to have_rejected_connection
  end

  it "rejects connection when user does not exist or is discarded" do
    token = jwt_for(user)
    user.discard!

    expect { connect "/cable?token=#{token}" }.to have_rejected_connection
  end
end
