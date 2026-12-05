# frozen_string_literal: true

# Daily maintenance sweep that renews expiring Google Calendar watch channels
# (max 7-day TTL) and performs a safety-net delta sync.
class Calendar::RenewWatchesJob < ApplicationJob
  queue_as :default

  def perform
    GoogleCalendarConnection.where.not(refresh_token: [ nil, "" ]).find_each do |connection|
      next unless connection.watch_expiring_soon?

      Calendar::RegisterWatchJob.perform_later(connection.id)
      Calendar::SyncGoogleEventsJob.perform_later(connection.id)
    end
  end
end
