# frozen_string_literal: true

class V1::Admin::AssetUploadsController < V1::ApplicationController
  include DirectAssetUploadable

  before_action :set_asset, only: %i[create_parts create_complete destroy]

  private

  def admin_upload_namespace?
    true
  end
end
