# frozen_string_literal: true

# app/controllers/v1/chat/rooms_controller.rb
class V1::Chat::RoomsController < V1::ApplicationController
  before_action :set_room, only: %i[show update destroy]

  # GET /v1/chat/rooms
  def index
    rooms = Chat::RoomService.list(current_user, index_params)
    limit = Chat::RoomService.bounded_limit(index_params[:limit])
    pagy, records = pagy(:offset, rooms, limit: limit)
    preload = Chat::RoomService.preload_summary_stats(records)

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOMS_FETCHED),
      **Chat::RoomSerializer.collection_pagy(records, pagy, params: preload)
    )
  end

  # GET /v1/chat/rooms/:id
  def show
    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOM_FETCHED),
      data: Chat::RoomSerializer.record(@room)
    )
  end

  # POST /v1/chat/rooms
  def create
    room = Chat::RoomService.create!(
      current_user,
      title: room_params[:title],
      category_id: room_params[:category_id]
    )

    render_json_response(
      status_code: 201,
      message: ai_message(MessageService::Ai::ROOM_CREATED),
      data: Chat::RoomSerializer.record(room)
    )
  rescue ActiveRecord::RecordNotFound
    render_not_found
  end

  # PUT /v1/chat/rooms/:id
  def update
    permitted = room_params
    has_title = permitted.key?(:title)
    has_category = permitted.key?(:category_id)
    title = permitted[:title]

    if (has_title && title.blank?) || (!has_title && !has_category)
      render_json_response(
        status_code: 422,
        message: ai_message(MessageService::Ai::TITLE_REQUIRED),
        error: ai_message(MessageService::Ai::TITLE_PARAMETER_MISSING)
      )
      return
    end

    room = Chat::RoomService.update!(
      @room,
      title: has_title ? title : nil,
      category_id: has_category ? permitted[:category_id] : :unmodified
    )

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOM_RENAMED),
      data: Chat::RoomSerializer.record(room)
    )
  rescue ActiveRecord::RecordNotFound
    render_not_found
  end

  # DELETE /v1/chat/rooms/:id
  def destroy
    Chat::RoomService.destroy!(@room)

    render_json_response(
      status_code: 200,
      message: ai_message(MessageService::Ai::ROOM_DELETED)
    )
  rescue Chat::RoomService::RoomBusyError => error
    render_json_response(
      status_code: 422,
      message: error.message,
      error: error.message
    )
  end

  private

  def index_params
    params.permit(:limit, :page, :category_id, :scope, :search)
  end

  def set_room
    @room = Chat::RoomService.find(current_user, params.permit(:id)[:id])
  rescue ActiveRecord::RecordNotFound
    render_not_found
  end

  def render_not_found
    render_json_response(
      status_code: 404,
      message: ai_message(MessageService::Ai::NOT_FOUND),
      error: ai_message(MessageService::Ai::NOT_FOUND)
    )
  end

  def room_params
    params.permit(:title, :category_id)
  end

  def permission_resource_name
    IamConstants::Resource::CHAT_ROOMS
  end

  def ai_message(key, **options)
    MessageService::Ai.t(key, **options)
  end
end
