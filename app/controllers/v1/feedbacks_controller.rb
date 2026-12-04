# app/controllers/v1/feedbacks_controller.rb

class V1::FeedbacksController < V1::ApplicationController
  skip_before_action :authenticate_user!, only: %i[create featured]
  skip_before_action :enforce_active_platform_session!, only: %i[create featured]

  # GET /v1/feedbacks/featured (Public curated testimonials for web landing)
  def featured
    feedbacks = Feedback.kept.featured.includes(:user).recent
    limit = index_params[:limit].presence || 12
    pagy, records = pagy(:offset, feedbacks, limit: limit)

    render_json_response(
      status_code: 200,
      message: feedback_message(MessageService::Feedback::FETCHED),
      **PublicFeedbackSerializer.collection_pagy(records, pagy)
    )
  end

  # POST /v1/feedbacks
  def create
    result = FeedbackService.create_with_reward(
      feedback_params,
      user: current_user,
      platform: platform_session
    )
    feedback = result[:feedback]
    reward = result[:reward]

    response_message =
      if reward[:granted]
        "Thank you! #{reward[:credits]} free credits have been added to your account."
      else
        feedback_message(MessageService::Feedback::CREATED)
      end

    render_json_response(
      status_code: 201,
      message: response_message,
      data: FeedbackSerializer.record(feedback),
      meta: {
        reward_granted: reward[:granted],
        reward_credits: reward[:credits],
        reward_already_claimed: reward[:already_claimed]
      }
    )
  rescue ActiveRecord::RecordInvalid => e
    render_json_response(
      status_code: 422,
      message: feedback_message(MessageService::Feedback::CREATED),
      error: e.record.errors.full_messages.join(", ")
    )
  end

  # GET /v1/feedbacks
  def index
    feedbacks = current_user.feedbacks.recent
    pagy, records = pagy(:offset, feedbacks, limit: index_params[:limit])

    render_json_response(
      status_code: 200,
      message: feedback_message(MessageService::Feedback::FETCHED),
      **FeedbackSerializer.collection_pagy(records, pagy)
    )
  end

  # GET /v1/feedbacks/:id
  def show
    feedback = current_user.feedbacks.find(params.permit(:id)[:id])

    render_json_response(
      status_code: 200,
      message: feedback_message(MessageService::Feedback::FETCHED),
      data: FeedbackSerializer.record(feedback)
    )
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: feedback_message(MessageService::Feedback::NOT_FOUND),
      error: feedback_message(MessageService::Feedback::NOT_FOUND)
    )
  end

  private

  def index_params
    params.permit(:limit, :page)
  end

  def feedback_params
    params.require(:feedback).permit(
      :content,
      :rating,
      :email,
      :category,
      :priority,
      :app_version,
      :os,
      :device,
      :browser,
      :page,
      metadata: {}
    )
  end

  def feedback_message(key, **options)
    MessageService::Feedback.t(key, **options)
  end
end
