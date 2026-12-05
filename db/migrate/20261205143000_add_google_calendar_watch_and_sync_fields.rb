# frozen_string_literal: true

class AddGoogleCalendarWatchAndSyncFields < ActiveRecord::Migration[8.1]
  def change
    change_table :google_calendar_connections, bulk: true do |t|
      t.string :watch_channel_id
      t.string :watch_resource_id
      t.string :watch_token
      t.datetime :watch_expires_at
      t.text :sync_token
      t.datetime :last_synced_at
    end

    add_index :google_calendar_connections,
              :watch_channel_id,
              unique: true,
              where: "watch_channel_id IS NOT NULL",
              name: "index_google_calendar_connections_on_watch_channel_id"
    add_index :google_calendar_connections, :watch_expires_at

    change_table :calendar_events, bulk: true do |t|
      t.string :external_id
      t.string :source, default: "manual", null: false
      t.string :meeting_url
    end

    add_index :calendar_events,
              %i[user_id source external_id],
              unique: true,
              where: "external_id IS NOT NULL AND discarded_at IS NULL",
              name: "index_calendar_events_on_user_source_external_id"
  end
end
