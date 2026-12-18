# frozen_string_literal: true

# app/services/chat/message_service.rb
module Chat
  class MessageService
    Error = Class.new(StandardError)

    class Result
      attr_reader :message, :job, :operation_id, :link, :messages

      def initialize(message:, job: nil, operation_id: nil, link: nil, messages: nil)
        @message = message
        @job = job
        @operation_id = operation_id
        @link = link
        @messages = messages || [ message ].compact
      end
    end

    LOG_PREFIX = "[Chat]".freeze

    class << self
      def list(room, params = {})
        room.messages.chronological.includes(assets: %i[thumbnail subtitles])
      end

      def admin_list(params = {})
        scope = if params[:discarded].to_s == "true"
                  ::Chat::Message.with_discarded.discarded.includes(:room)
        else
                  ::Chat::Message.kept.includes(:room)
        end

        scope = scope.where(room_id: params[:room_id]) if params[:room_id].present?
        scope = scope.where(role: params[:role]) if params[:role].present?
        scope = scope.joins(:room).where(chat_rooms: { user_id: params[:user_id] }) if params[:user_id].present?
        scope.order(SortConstants::Columns::CHAT_MSG.first => SortConstants::Order::DESC)
      end

      def find(id, with_discarded: false)
        scope = with_discarded ? ::Chat::Message.with_discarded : ::Chat::Message.kept
        scope.find(id)
      end

      def update!(message, attributes)
        message.update!(attributes)
        message
      end

      def discard!(message)
        message.discard!
        message
      end

      def undiscard!(message)
        message.undiscard!
        message
      end

      def destroy!(message)
        message.destroy!
      end

      def clear_history!(room)
        raise Error, ::MessageService::Ai.t(::MessageService::Ai::ROOM_BUSY) if room.processing?

        room.messages.destroy_all
      end

      def send_user_message!(user:, room:, content:)
        chunks = Chat::TextService.chunk(content)
        split_id = chunks.size > 1 ? SecureRandom.uuid : nil
        messages = []

        room.with_lock do
          chunks.each_with_index do |chunk_text, index|
            metadata = {}
            if split_id
              metadata[AiConstants::ChunkMetadata::SPLIT_ID] = split_id
              metadata[AiConstants::ChunkMetadata::CHUNK_INDEX] = index
              metadata[AiConstants::ChunkMetadata::TOTAL_CHUNKS] = chunks.size
            end

            msg = room.messages.create!(
              role: AiConstants::ChatRole::USER,
              content: chunk_text,
              metadata: metadata
            )
            messages << msg
          end
          room.update_title_from_first_message! if default_room_title?(room)
        end

        messages.size > 1 ? messages : messages.first
      end

      def queue_ai_response!(user:, room:, content:, profile_key: nil, context: nil, system_prompt: nil, atom_id: nil, atom_title: nil, locale: nil, calendar_snapshot: nil)
        slash = profile_key.blank? ? Ai::ProfileService.resolve_slash_command(content) : nil
        resolved_key = profile_key.presence || slash&.dig(:profile_key)
        profile = Ai::ProfileService.resolve!(resolved_key)
        chunks = Chat::TextService.chunk(content)
        split_id = chunks.size > 1 ? SecureRandom.uuid : nil
        messages = []
        message = nil
        job = nil
        operation_id = nil
        link = nil

        room.with_lock do
          raise Error, ::MessageService::Ai.t(::MessageService::Ai::ALREADY_PROCESSING) if room.processing?

          chunks.each_with_index do |chunk_text, index|
            is_last = (index == chunks.size - 1)
            metadata = {}
            if split_id
              metadata[AiConstants::ChunkMetadata::SPLIT_ID] = split_id
              metadata[AiConstants::ChunkMetadata::CHUNK_INDEX] = index
              metadata[AiConstants::ChunkMetadata::TOTAL_CHUNKS] = chunks.size
            end

            if is_last
              metadata["status"] = Chat::Message::STATUSES[:queued]
              metadata["system_prompt"] = (slash.present? ? profile.system_prompt : system_prompt.presence || profile.system_prompt)
              metadata["slash_command"] = slash[:command] if slash.present?
              metadata["temperature"] = profile.temperature.to_f
              metadata["max_tokens"] = profile.max_output_tokens
              metadata["context"] = context.presence
              metadata["atom_id"] = atom_id.presence
              metadata["atom_title"] = atom_title.presence&.to_s&.truncate(120)
              metadata["timezone"] = Current.timezone.presence
              metadata["locale"] = LocaleService.normalize(locale)

              message = room.messages.create!(
                role: AiConstants::ChatRole::USER,
                content: chunk_text,
                metadata: metadata,
                ai_profile: profile
              )
            else
              message = room.messages.create!(
                role: AiConstants::ChatRole::USER,
                content: chunk_text,
                metadata: metadata
              )
            end
            messages << message
          end

          normalized_calendar = Ai::CalendarRetriever.normalize_snapshot(calendar_snapshot)
          job = if normalized_calendar.present?
                  Chat::ProcessMessageJob.perform_later(message.id, calendar_snapshot: normalized_calendar)
          else
                  Chat::ProcessMessageJob.perform_later(message.id)
          end
          operation_id = operation_id_for(message)
          link = link_for(room)
        end

        Result.new(message: message, job: job, operation_id: operation_id, link: link, messages: messages)
      end

      def process_ai_response!(message_id, calendar_snapshot: nil)
        message = Chat::Message.find(message_id)
        return if message.ai_status == Chat::Message::STATUSES[:completed]

        update_status!(message, Chat::Message::STATUSES[:processing])

        result = Ai::RunService.execute_chat(
          user: message.room.user,
          feature: AiConstants::RunFeature::CHAT,
          profile_key: message.ai_profile&.key || AiConstants::ProfileKey::CHAT,
          messages: conversation_for(message, calendar_snapshot: calendar_snapshot),
          chat_message: message,
          metadata: { AiConstants::RequestMetadata::ROOM_ID => message.room_id }
        )

        raise Ai::Providers::Error, result[:error] if result[:error].present?

        choice = result.dig("choices", 0) || {}
        message_obj = choice["message"] || {}
        response = message_obj["content"]
        raise Ai::Providers::Error, ::MessageService::Ai.t(::MessageService::Ai::NO_RESPONSE) if response.blank?

        assistant_message = persist_response!(message, response, result)
        notify_completed(message, assistant_message)
      rescue Ai::Providers::Error => error
        update_status!(message, Chat::Message::STATUSES[:processing], error: error.message) if message.present?
        raise
      rescue StandardError => error
        fail_ai_response!(message_id, error)
        raise
      end

      def fail_ai_response!(message_id, error)
        message = Chat::Message.find_by(id: message_id)
        return unless message
        return if message.ai_status == Chat::Message::STATUSES[:completed]

        update_status!(message, Chat::Message::STATUSES[:failed], error: error.message)

        room = message.room
        alert = ::MessageService::Ai.t(::MessageService::Ai::RESPONSE_FAILED)
        data = {
          type: NotificationConstants::NotificationType::AI_RESPONSE_FAILED,
          room_id: room.id,
          message_id: message.id,
          error: error.message
        }

        ::NotificationService::Center.notify(
          user_id: room.user_id,
          title: alert,
          message: alert,
          data: data,
          operation_id: operation_id_for(message),
          operation_type: NotificationConstants::OperationType::AI_RESPONSE,
          operation_status: NotificationConstants::OperationStatus::FAILED,
          link: link_for(room),
          send_push: true,
          send_socket: true,
          send_email: false
        )
      end

      private

      def operation_id_for(message)
        "ai_response:#{message.id}"
      end

      def link_for(room)
        "/ai?room_id=#{room.id}"
      end

      def update_status!(message, status, error: nil)
        message.ai_status = status
        message.ai_error = error if error.present?
        message.save!
      end

      def conversation_for(message, calendar_snapshot: nil)
        history_limit = message.ai_profile&.history_max_messages || AiConstants::Defaults::HISTORY_MAX_MESSAGES
        history = message.room.messages
                         .where("created_at < :time OR (created_at = :time AND id < :id)", time: message.created_at, id: message.id)
                         .chronological
                         .last(history_limit)

        all_messages = history + [ message ]

        grouped = []
        all_messages.each do |msg|
          split_id = msg.metadata&.dig(AiConstants::ChunkMetadata::SPLIT_ID)
          if split_id.present? && grouped.last && grouped.last[:split_id] == split_id && grouped.last[:role] == msg.role
            grouped.last[:content] = "#{grouped.last[:content]}\n\n#{msg.content}"
          else
            grouped << {
              role: msg.role,
              content: msg.content,
              split_id: split_id
            }
          end
        end

        payload = grouped.map do |item|
          text = item[:content]
          if item[:role] == AiConstants::ChatRole::USER && text.to_s.strip.start_with?("/")
            if (parsed_slash = Ai::ProfileService.resolve_slash_command(text))
              text = parsed_slash[:content]
            end
          end
          { role: item[:role], content: text }
        end

        system_prompt = message.ai_system_prompt.presence || message.ai_profile&.system_prompt
        response_language = LocaleService.language_name(message.metadata&.dig("locale"))
        mmi_directive = format(AiConstants::AiPrompt::MMI_OUTPUT_GUIDANCE, language: response_language)
        timezone = message.metadata&.dig("timezone").presence || Current.timezone.presence || "UTC"
        zone_now = Time.current.in_time_zone(TimeService.resolve_zone(timezone))
        temporal_grounding = format(
          AiConstants::Defaults::TEMPORAL_GROUNDING,
          now: zone_now.strftime("%A, %b %-d, %Y, %-I:%M %p (%:z)")
        )
        context = message.ai_context.presence
        server_context = server_note_context_for(
          message,
          client_context: context,
          calendar_snapshot: calendar_snapshot
        )

        combined_system = [
          system_prompt,
          mmi_directive,
          temporal_grounding,
          AiConstants::Defaults::RESPONSE_SAFETY_GUARD,
          context,
          server_context
        ].compact_blank.join("\n\n")
        payload.unshift(role: AiConstants::ChatRole::SYSTEM, content: combined_system) if combined_system.present?

        payload
      end

      def default_room_title?(room)
        room.title == ::MessageService::Ai.t(::MessageService::Ai::DEFAULT_ROOM_TITLE)
      end

      def persist_response!(user_message, response_text, result)
        cleaned_text = sanitize_assistant_response(response_text, user: user_message.room&.user)
        chunks = Chat::TextService.chunk(cleaned_text)
        split_id = chunks.size > 1 ? SecureRandom.uuid : nil
        assistant_messages = []
        usage = result["usage"] || {}
        model = result["model"] || user_message.ai_profile&.model

        Chat::Message.transaction do
          chunks.each_with_index do |chunk_text, index|
            metadata = {
              "status" => Chat::Message::STATUSES[:completed],
              "model" => model
            }
            if split_id
              metadata[AiConstants::ChunkMetadata::SPLIT_ID] = split_id
              metadata[AiConstants::ChunkMetadata::CHUNK_INDEX] = index
              metadata[AiConstants::ChunkMetadata::TOTAL_CHUNKS] = chunks.size
            end
            metadata["usage"] = usage if index == 0

            msg = user_message.room.messages.create!(
              role: AiConstants::ChatRole::ASSISTANT,
              content: chunk_text,
              ai_profile: user_message.ai_profile,
              metadata: metadata
            )
            assistant_messages << msg
          end

          user_message.ai_assistant_message_id = assistant_messages.first.id
          user_message.ai_status = Chat::Message::STATUSES[:completed]
          user_message.ai_error = nil
          user_message.save!

          room = user_message.room
          room.update_title_from_first_message! if default_room_title?(room)
        end

        assistant_messages.size > 1 ? assistant_messages : assistant_messages.first
      end

      def notify_completed(user_message, assistant_response)
        room = user_message.room
        message_text = ::MessageService::Ai.t(::MessageService::Ai::RESPONSE_READY)
        first_message = assistant_response.is_a?(Array) ? assistant_response.first : assistant_response
        message_ids = assistant_response.is_a?(Array) ? assistant_response.map(&:id) : [ assistant_response.id ]

        data = {
          type: NotificationConstants::NotificationType::AI_RESPONSE_READY,
          room_id: room.id,
          message_id: first_message.id,
          message_ids: message_ids
        }

        ::NotificationService::Center.notify(
          user_id: room.user_id,
          title: message_text,
          message: message_text,
          data: data,
          operation_id: operation_id_for(user_message),
          operation_type: NotificationConstants::OperationType::AI_RESPONSE,
          operation_status: NotificationConstants::OperationStatus::COMPLETED,
          link: link_for(room),
          send_push: true,
          send_socket: true,
          send_email: false
        )
      end

      # Ensures the model always has fresh access to the user's atom notes:
      # 1. If a specific atom_id is attached, include its latest persisted note
      #    (unless the client context already contains it).
      # 2. If the client sent no context at all (e.g. web chat or unpinned Ask
      #    Atomic), load notes from the room's neuron (category) or the user's
      #    recent noted atoms so AI can answer questions about user notes.
      def server_note_context_for(message, client_context:, calendar_snapshot: nil)
        user = message.room&.user
        return nil if user.nil?

        atom_id = message.metadata&.dig("atom_id").presence
        timezone = message.metadata&.dig("timezone").presence || Current.timezone.presence || "UTC"

        Ai::ContextPipeline.build_context(
          user: user,
          query: message.content,
          room: message.room,
          atom_id: atom_id,
          timezone: timezone,
          calendar_snapshot: calendar_snapshot
        )
      rescue StandardError => e
        Rails.logger.warn("#{LOG_PREFIX} server_note_context_for skipped: #{e.message}")
        nil
      end

      UUID_REGEX = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

      def sanitize_assistant_response(text, user: nil)
        cleaned = text.to_s.dup
        cleaned.gsub!(/\s*\(\`?(?:memory_stats|memory_scope|total_matching_atoms|total_workspace_atoms|shown_atoms)\`?\)/i, "")
        cleaned.gsub!(/\s*\(\`?(?:id:\s*)?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\`?\)/i, "")
        cleaned.gsub!(/\s*\(\`?\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z\`?\)/, "")
        # Collapse literal or real newlines inside markdown link labels before normalizing URLs.
        cleaned.gsub!(/\[([^\]]+)\]\(/) do
          label = Regexp.last_match(1).gsub(/\\r?\\n|\r?\n/, " ").gsub(/\s+/, " ").strip
          "[#{label}]("
        end
        # Unwrap backtick-wrapped markdown links/URLs and angle-bracket URLs, and normalize missing leading slashes or singular paths.
        cleaned.gsub!(/`(\[[^\]]+\]\([^)]+\))`/, '\1')
        cleaned.gsub!(/\]\(\s*[`<]([^`>\s]+)[`>]\s*\)/, '](\1)')
        cleaned.gsub!(/\]\((?:\/)?atoms?\/([^)\s]+)\)/i, '](/atoms/\1)')
        cleaned.gsub!(/\]\((?:\/)?(?:spaces?|molecules?|neurons?)\/([^)\s]+)\)/i, '](/spaces/\1)')
        cleaned.gsub!(/\]\((?:\/)?contacts?\/([^)\s]+)\)/i, '](/contacts/\1)')
        # Strip placeholder template entity links like [Title](/atoms/<id>).
        cleaned.gsub!(/\[([^\]]+)\]\((?:atomicos:\/\/|\/)?(?:atoms|spaces|contacts)\/<[^>]+>\)/i, '\1')
        # Never allow standalone dates or non-URL targets to render as fake clickable links.
        cleaned.gsub!(/\[(\d{4}-\d{2}-\d{2}|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2},\s+\d{4})\]\([^)]+\)/i, '\1')
        cleaned.gsub!(/\[([^\]]+)\]\((?!\/|https?:\/\/|atomicos:\/\/|mailto:|tel:)[^)]+\)/i, '\1')
        cleaned = strip_unverified_entity_links(cleaned, user) if user.present?
        cleaned.gsub!(/ {2,}([.,;:!?])/, '\1')
        cleaned.strip
      end

      def strip_unverified_entity_links(text, user)
        pattern = /\[([^\]]+)\]\(((?:atomicos:\/\/|\/)(atoms|spaces|contacts)\/([^)\s?#]+))\)/i
        matches = text.scan(pattern)
        return text if matches.empty?

        atom_ids = []
        space_ids = []
        contact_ids = []
        matches.each do |_label, _url, kind, raw_id|
          next unless raw_id.match?(UUID_REGEX)

          case kind.downcase
          when "atoms" then atom_ids << raw_id
          when "spaces" then space_ids << raw_id
          when "contacts" then contact_ids << raw_id
          end
        end

        valid_atoms = atom_ids.any? ? user.atoms.kept.where(id: atom_ids.uniq).pluck(:id).to_set : Set.new
        valid_spaces = space_ids.any? ? user.categories.kept.where(id: space_ids.uniq).pluck(:id).to_set : Set.new
        valid_contacts = contact_ids.any? ? user.contacts.kept.where(id: contact_ids.uniq).pluck(:id).to_set : Set.new

        text.gsub(pattern) do
          label = Regexp.last_match(1)
          url = Regexp.last_match(2)
          kind = Regexp.last_match(3).downcase
          target_id = Regexp.last_match(4)

          verified = case kind
          when "atoms" then valid_atoms.include?(target_id)
          when "spaces" then valid_spaces.include?(target_id)
          when "contacts" then valid_contacts.include?(target_id)
          else false
          end

          verified ? "[#{label}](#{url})" : label
        end
      end
    end
  end
end
