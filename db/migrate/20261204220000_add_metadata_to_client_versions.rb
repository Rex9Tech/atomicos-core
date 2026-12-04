# frozen_string_literal: true

class AddMetadataToClientVersions < ActiveRecord::Migration[8.1]
  def change
    add_column :client_versions, :metadata, :jsonb, default: {}, null: false
  end
end
