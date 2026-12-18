# frozen_string_literal: true

# app/services/ai/context_pipeline.rb
# Orchestrates workspace and external context providers for Ask AtomicOS.
# Built-in recall runs through Ai::MemoryRetriever; future MCP providers
# (e.g., Google Drive or calendar connectors) implement `.fetch(user:, query:, room:, atom_id:)`
# and plug into `.register_provider`.
module Ai
  class ContextPipeline
    LOG_PREFIX = "[Ai::ContextPipeline]".freeze

    class << self
      def default_providers
        @default_providers ||= [ Ai::MemoryRetriever, Ai::CalendarRetriever ]
      end

      def register_provider(provider)
        return if default_providers.include?(provider)

        default_providers << provider
      end

      def build_context(user:, query:, room: nil, atom_id: nil, timezone: nil, calendar_snapshot: nil, providers: default_providers)
        return nil if user.nil?

        sections = Array(providers).filter_map do |provider|
          fetch_from_provider(
            provider,
            user: user,
            query: query,
            room: room,
            atom_id: atom_id,
            timezone: timezone,
            calendar_snapshot: calendar_snapshot
          )
        end

        sections.compact_blank.join("\n\n").presence
      end

      private

      def fetch_from_provider(provider, user:, query:, room:, atom_id:, timezone: nil, calendar_snapshot: nil)
        kwargs = { user: user, query: query, room: room, atom_id: atom_id }
        params = provider.method(:fetch).parameters
        kwargs[:timezone] = timezone if params.any? { |_, name| name == :timezone }
        kwargs[:calendar_snapshot] = calendar_snapshot if params.any? { |_, name| name == :calendar_snapshot }
        provider.fetch(**kwargs)
      rescue StandardError => e
        Rails.logger.warn("#{LOG_PREFIX} #{provider} skipped: #{e.message}")
        nil
      end
    end
  end
end
