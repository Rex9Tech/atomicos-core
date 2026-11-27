class CreateGoogleCalendarConnections < ActiveRecord::Migration[8.1]
  # Server-side Google Calendar API connection (one per user): OAuth tokens,
  # the alert preferences mirrored from the app, and reminder dedupe state.
  def change
    create_table :google_calendar_connections, id: :uuid do |t|
      t.references :user, null: false, foreign_key: true, type: :uuid,
                          index: { unique: true }
      t.string :google_email
      t.text :access_token
      t.text :refresh_token
      t.datetime :expires_at
      t.string :scope
      t.boolean :alerts_enabled, default: true, null: false
      t.integer :alert_lead_minutes, default: 10, null: false
      t.jsonb :notified_events, default: {}, null: false
      t.datetime :connected_at

      # Standard audit + soft-delete columns — ApplicationRecord includes
      # Discard::Model + Auditable for every model.
      t.datetime :discarded_at, index: true
      t.datetime :undiscarded_at
      t.uuid :created_by_id, index: true
      t.uuid :updated_by_id, index: true
      t.uuid :discarded_by_id, index: true
      t.uuid :undiscarded_by_id, index: true
      t.timestamps
    end
  end
end
