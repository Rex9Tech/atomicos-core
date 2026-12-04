# frozen_string_literal: true

class AddAuditColumnsToClientLogs < ActiveRecord::Migration[8.1]
  def change
    add_column :client_logs, :discarded_by_id, :uuid
    add_column :client_logs, :undiscarded_at, :datetime
    add_column :client_logs, :undiscarded_by_id, :uuid
  end
end
