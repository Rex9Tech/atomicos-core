require "rails_helper"

RSpec.describe GoogleCalendarConnection, type: :model do
  let(:user) { create(:user) }

  it "stores the tokens the API client works from" do
    connection = user.create_google_calendar_connection!(
      access_token: "access-123",
      refresh_token: "refresh-123",
      connected_at: Time.current
    )

    expect(connection.reload.access_token).to eq("access-123")
    expect(connection.reload.refresh_token).to eq("refresh-123")
  end

  it "is authorized only once a refresh token is stored" do
    connection = user.build_google_calendar_connection(access_token: "a")
    expect(connection.authorized?).to be(false)

    connection.refresh_token = "r"
    expect(connection.authorized?).to be(true)
  end

  it "reports expiry from the stored instant" do
    connection = user.build_google_calendar_connection

    expect(connection.expired?).to be(true)

    connection.expires_at = 10.minutes.from_now
    expect(connection.expired?).to be(false)

    connection.expires_at = 1.minute.ago
    expect(connection.expired?).to be(true)
  end
end
