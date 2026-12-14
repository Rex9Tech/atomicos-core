# frozen_string_literal: true

# app/services/chat/room_resolver.rb
module Chat
  # Routes new or one-tap AI conversations into the right Space and chat thread:
  # - `create_new: true` always starts a fresh thread (supporting multiple chats per Space).
  # - `topic_key` reuses an existing thread for the same contact/atom/topic, or infers
  #   its best-matching Space when starting fresh.
  # - `category_id` without `create_new` resumes the most recent thread in that Space.
  class RoomResolver
    MAX_TITLE_LENGTH = 120

    class << self
      def resolve!(user:, category_id: nil, atom_id: nil, contact_name: nil, topic_key: nil, title: nil, create_new: false)
        explicit_category = category_id.present? ? user.categories.kept.find_by(id: category_id) : nil
        target_category = explicit_category&.general? ? nil : explicit_category

        if ActiveModel::Type::Boolean.new.cast(create_new)
          return create_room!(
            user: user,
            category: target_category,
            title: title,
            topic_key: topic_key
          )
        end

        normalized_topic = normalize_topic_key(topic_key)
        if normalized_topic.present?
          existing = user.rooms.kept
                         .where("metadata ->> 'topic_key' = ?", normalized_topic)
                         .recent
                         .first
          return existing if existing.present?

          inferred_category = target_category || (explicit_category&.general? ? nil : infer_category(user: user, atom_id: atom_id, contact_name: contact_name))
          return create_room!(
            user: user,
            category: inferred_category,
            title: title,
            topic_key: normalized_topic
          )
        end

        if explicit_category.present?
          scope = explicit_category.general? ? [ nil, explicit_category.id ] : explicit_category.id
          existing = user.rooms.kept
                         .where(category_id: scope)
                         .recent
                         .first
          return existing if existing.present?

          return create_room!(
            user: user,
            category: target_category,
            title: title
          )
        end

        create_room!(user: user, category: nil, title: title)
      end

      private

      def create_room!(user:, category:, title:, topic_key: nil)
        default_title = ::MessageService::Ai.t(::MessageService::Ai::DEFAULT_ROOM_TITLE)
        resolved_title = title.to_s.strip.presence || category&.name || default_title
        resolved_title = resolved_title.truncate(MAX_TITLE_LENGTH)

        metadata = {}
        normalized_topic = normalize_topic_key(topic_key)
        metadata["topic_key"] = normalized_topic if normalized_topic.present?

        user.rooms.create!(
          title: resolved_title,
          category: category,
          metadata: metadata
        )
      end

      def normalize_topic_key(topic_key)
        cleaned = topic_key.to_s.strip.downcase
        cleaned.presence
      end

      def infer_category(user:, atom_id:, contact_name:)
        if atom_id.present?
          atom = user.atoms.kept.find_by(id: atom_id)
          cat = atom&.category
          return cat if cat&.kept? && !cat.general?
        end

        clean_name = contact_name.to_s.strip.downcase
        return nil if clean_name.blank?

        matched_category_id = user.atoms.kept
                                  .where.not(category_id: nil)
                                  .joins(:category)
                                  .merge(Category.kept)
                                  .where.not(categories: { slug: Category::GENERAL_SLUG })
                                  .joins(atom_contacts: :contact)
                                  .where("LOWER(contacts.display_name) = :q OR LOWER(contacts.email) = :q", q: clean_name)
                                  .group(:category_id)
                                  .order(Arel.sql("COUNT(*) DESC"))
                                  .pick(:category_id)

        matched_category_id ||= user.atoms.kept
                                    .where.not(category_id: nil)
                                    .joins(:category)
                                    .merge(Category.kept)
                                    .where.not(categories: { slug: Category::GENERAL_SLUG })
                                    .where(
                                      "EXISTS (SELECT 1 FROM jsonb_array_elements_text(COALESCE(atoms.entities -> 'people', '[]'::jsonb)) AS person WHERE LOWER(person) = ?)",
                                      clean_name
                                    )
                                    .group(:category_id)
                                    .order(Arel.sql("COUNT(*) DESC"))
                                    .pick(:category_id)

        return nil if matched_category_id.blank?

        user.categories.kept.find_by(id: matched_category_id)
      end
    end
  end
end
