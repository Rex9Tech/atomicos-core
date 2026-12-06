# frozen_string_literal: true

class AddMetadataToClientVersions < ActiveRecord::Migration[8.1]
  def up
    if column_exists?(:client_versions, :metadata)
      change_column_default :client_versions, :metadata, from: {}, to: {}
      change_column_null :client_versions, :metadata, false, {}
    else
      add_column :client_versions, :metadata, :jsonb, default: {}, null: false
    end
  end

  def down
    change_column_null :client_versions, :metadata, true
  end
end
