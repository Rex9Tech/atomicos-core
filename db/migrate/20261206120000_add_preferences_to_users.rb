# frozen_string_literal: true

# Adds typed notification/reminder preferences JSONB to users (alerts_enabled,
# alert_lead_minutes) so smart push reminders work natively without any external
# Google Calendar connection.
class AddPreferencesToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :preferences, :jsonb, default: {}, null: false
  end
end
