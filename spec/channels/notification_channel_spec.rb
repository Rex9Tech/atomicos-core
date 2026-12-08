# frozen_string_literal: true

require "rails_helper"

RSpec.describe NotificationChannel, type: :channel do
  let(:user) { create(:user) }

  it "subscribes to the user's personal notification stream" do
    stub_connection current_user: user

    subscribe

    expect(subscription).to be_confirmed
    expect(subscription).to have_stream_from("notification_user_#{user.id}")
  end
end
