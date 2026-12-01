require "rails_helper"

RSpec.describe "V1::Feedbacks#featured", type: :request do
  def create_feedback(user, content, featured:)
    Feedback.create!(
      user: user,
      content: content,
      category: FeedbackConstants::Category::GENERAL,
      priority: FeedbackConstants::Priority::MEDIUM,
      status: FeedbackConstants::Status::NEW,
      platform: AuthConstants::Platform::WEB,
      featured: featured
    )
  end

  it "serves only featured feedback publicly, without private fields" do
    user = create(:user, name: "Aung Aung")
    create_feedback(user, "The best meeting tool I have used.", featured: true)
    create_feedback(user, "Should stay private.", featured: false)

    get "/v1/feedbacks/featured"

    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    attributes = body["data"].map { |item| item["attributes"] }

    expect(attributes.size).to eq(1)
    entry = attributes.first
    expect(entry["content"]).to eq("The best meeting tool I have used.")
    expect(entry["user_name"]).to eq("Aung Aung")
    expect(entry).not_to have_key("user_email")
    expect(entry).not_to have_key("admin_notes")
    expect(entry).not_to have_key("metadata")
  end

  it "does not require authentication" do
    get "/v1/feedbacks/featured"

    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body["data"]).to eq([])
  end
end
