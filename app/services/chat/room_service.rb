# frozen_string_literal: true

# app/services/chat/room_service.rb
module Chat
  class RoomService
    Error = Class.new(StandardError)
    RoomBusyError = Class.new(Error)

    GENERAL_SCOPE = "general".freeze
    DEFAULT_PAGE_LIMIT = 25
    MAX_PAGE_LIMIT = 100

    class << self
      def list(user, filters = {})
        params = filters.to_h.symbolize_keys
        scope = user.rooms.kept.includes(:category).recent

        search = params[:search].to_s.strip
        if search.present?
          pattern = "%#{ActiveRecord::Base.sanitize_sql_like(search)}%"
          scope = scope.where("chat_rooms.title ILIKE ?", pattern)
        end

        scope_filter = params[:scope].to_s.strip.downcase
        category_id = params[:category_id].presence
        general_id = user.general_category&.id

        if scope_filter == GENERAL_SCOPE || (general_id.present? && category_id.to_s == general_id.to_s)
          scope = scope.where(category_id: [ nil, general_id ].uniq)
        elsif category_id.present?
          return scope.none unless user.categories.kept.exists?(id: category_id)

          scope = scope.where(category_id: category_id)
        end

        scope
      end

      def bounded_limit(raw_limit)
        limit = raw_limit.to_i
        return DEFAULT_PAGE_LIMIT if limit <= 0

        [ limit, MAX_PAGE_LIMIT ].min
      end

      def preload_summary_stats(rooms)
        room_ids = Array(rooms).map(&:id)
        if room_ids.empty?
          return { message_counts: {}, last_messages: {}, processing_ids: Set.new }
        end

        message_counts = ::Chat::Message.kept.where(room_id: room_ids).group(:room_id).count
        last_messages = ::Chat::Message.kept
                                       .where(room_id: room_ids)
                                       .select("DISTINCT ON (room_id) room_id, content")
                                       .order(Arel.sql("room_id, created_at DESC, id DESC"))
                                       .each_with_object({}) { |msg, map| map[msg.room_id] = msg.content }
        processing_ids = ::Chat::Message.kept
                                        .ai_processing
                                        .where(room_id: room_ids)
                                        .distinct
                                        .pluck(:room_id)
                                        .to_set

        {
          message_counts: message_counts,
          last_messages: last_messages,
          processing_ids: processing_ids
        }
      end

      def default_general_room!(user)
        general_id = user.general_category&.id
        existing = user.rooms.kept.where(category_id: [ nil, general_id ].uniq).recent.first
        return existing if existing.present?

        user.rooms.create!(
          title: ::MessageService::Ai.t(::MessageService::Ai::DEFAULT_ROOM_TITLE),
          category: nil
        )
      end

      def admin_list(params = {})
        scope = if params[:discarded].to_s == "true"
                  ::Chat::Room.with_discarded.discarded.includes(:user, :category)
        else
                  ::Chat::Room.kept.includes(:user, :category)
        end

        scope = scope.where(user_id: params[:user_id]) if params[:user_id].present?
        scope.order(SortConstants::Columns::CHAT_ROOM.first => SortConstants::Order::DESC)
      end

      def find(user, id)
        user.rooms.kept.find(id)
      end

      def admin_find(id, with_discarded: false)
        scope = with_discarded ? ::Chat::Room.with_discarded : ::Chat::Room.kept
        scope.find(id)
      end

      def create!(user, title: nil, category_id: nil)
        default_title = ::MessageService::Ai.t(::MessageService::Ai::DEFAULT_ROOM_TITLE)
        category = resolve_category!(user, category_id)
        user.rooms.create!(
          title: title.presence || default_title,
          category: category
        )
      end

      def update!(room, title: nil, category_id: :unmodified)
        attributes = {}
        attributes[:title] = title if title.present?
        if category_id != :unmodified
          attributes[:category] = resolve_category!(room.user, category_id)
        end
        room.update!(attributes) if attributes.present?
        room
      end

      def discard!(room)
        raise RoomBusyError, ::MessageService::Ai.t(::MessageService::Ai::ROOM_BUSY) if busy?(room)

        room.discard!
        room
      end

      def undiscard!(room)
        room.undiscard!
        room
      end

      def destroy!(room)
        raise RoomBusyError, ::MessageService::Ai.t(::MessageService::Ai::ROOM_BUSY) if busy?(room)

        room.destroy!
      end

      def busy?(room)
        room.processing?
      end

      private

      def resolve_category!(user, category_id)
        return nil if category_id.blank?

        category = user.categories.kept.find(category_id)
        category.general? ? nil : category
      end
    end
  end
end
