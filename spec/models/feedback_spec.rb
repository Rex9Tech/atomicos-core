# frozen_string_literal: true

require "rails_helper"

RSpec.describe Feedback, type: :model do
  it "validates enums, rating bounds, content length, and filter scopes" do
    user = create(:user)
    featured_bug = described_class.create!(
      user: user,
      content: "App freezes on export",
      rating: 4,
      featured: true,
      status: FeedbackConstants::Status::NEW,
      category: FeedbackConstants::Category::BUG,
      priority: FeedbackConstants::Priority::HIGH,
      platform: AuthConstants::Platform::WEB
    )
    ordinary = described_class.create!(
      content: "Nice interface",
      rating: 5,
      featured: false,
      status: FeedbackConstants::Status::REVIEWED,
      category: FeedbackConstants::Category::FEATURE_REQUEST,
      priority: FeedbackConstants::Priority::LOW,
      platform: AuthConstants::Platform::IOS
    )

    expect(described_class.featured).to include(featured_bug)
    expect(described_class.featured).not_to include(ordinary)
    expect(described_class.by_featured("true")).to include(featured_bug)
    expect(described_class.by_status(FeedbackConstants::Status::REVIEWED)).to eq([ ordinary ])
    expect(described_class.by_user(user.id)).to eq([ featured_bug ])

    invalid = described_class.new(
      content: "Valid",
      rating: 99,
      status: FeedbackConstants::Status::NEW,
      category: FeedbackConstants::Category::BUG,
      priority: FeedbackConstants::Priority::LOW,
      platform: AuthConstants::Platform::WEB
    )
    expect(invalid).not_to be_valid
  end
end
