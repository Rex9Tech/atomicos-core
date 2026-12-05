# frozen_string_literal: true

class RelaxAssetsParentAssetIdIndex < ActiveRecord::Migration[8.1]
  def up
    remove_index :assets, name: "index_assets_on_parent_asset_id", if_exists: true
    add_index :assets, :parent_asset_id, name: "index_assets_on_parent_asset_id"
  end

  def down
    remove_index :assets, name: "index_assets_on_parent_asset_id", if_exists: true
    add_index :assets, :parent_asset_id, unique: true, name: "index_assets_on_parent_asset_id"
  end
end
