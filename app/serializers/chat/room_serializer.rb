# app/serializers/chat/room_serializer.rb

class Chat::RoomSerializer < ApplicationSerializer
  attributes :id, :title, :metadata, :created_at, :updated_at, :category_id

  attribute :category_name do |room|
    room.category&.kept? ? room.category.name : nil
  end

  attribute :is_general do |room|
    room.category_id.nil? || room.category&.general? == true
  end

  attribute :topic_key do |room|
    room.metadata&.dig("topic_key")
  end

  attribute :user_id do |room|
    room.user_id
  end

  attribute :message_count do |room, params|
    counts = params && params[:message_counts]
    counts ? counts.fetch(room.id, 0) : room.message_count
  end

  attribute :last_message do |room, params|
    last_messages = params && params[:last_messages]
    last_messages ? last_messages[room.id] : room.last_message&.content
  end

  attribute :processing do |room, params|
    processing_ids = params && params[:processing_ids]
    processing_ids ? processing_ids.include?(room.id) : room.processing?
  end

  belongs_to :user, serializer: UserSerializer
  has_many :messages, serializer: Chat::MessageSerializer
end
