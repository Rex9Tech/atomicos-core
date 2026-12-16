# frozen_string_literal: true

# Shared action flow for V1::AssetUploadsController and
# V1::Admin::AssetUploadsController. Keeps user and admin endpoints DRY with
# explicit ownership / IAM scoping defined on each host controller.
module DirectAssetUploadable
  extend ActiveSupport::Concern

  # POST /.../assets/uploads/init
  def create_init
    p = init_params
    result = AssetUploads::DirectUploadService.init!(
      user: current_user,
      filename: p[:filename],
      size_bytes: p[:size_bytes],
      content_type: p[:content_type],
      type: p[:type],
      title: p[:title],
      description: p[:description],
      assetable_type: p[:assetable_type],
      assetable_id: p[:assetable_id],
      parent_asset_id: p[:parent_asset_id],
      duration_secs: p[:duration_secs],
      admin_namespace: admin_upload_namespace?,
      public_host: resolved_public_host
    )

    render_json_response(
      status_code: 201,
      message: asset_message(MessageService::Asset::DIRECT_UPLOAD_INITIALIZED),
      data: init_payload(result[:asset], result[:upload])
    )
  rescue AssetUploads::DirectUploadService::BaseError => e
    render_json_response(status_code: e.status_code, message: e.message, error: e.message)
  rescue StorageService::Error => e
    Rails.error.report(e)
    message = asset_message(MessageService::Asset::STORAGE_UPLOAD_FAILED)
    render_json_response(status_code: 500, message: message, error: message)
  end

  # POST /.../assets/uploads/:id/parts
  def create_parts
    result = AssetUploads::DirectUploadService.presign_parts!(
      asset: @asset,
      part_numbers: parts_params[:part_numbers],
      public_host: resolved_public_host
    )

    render_json_response(
      status_code: 200,
      message: asset_message(MessageService::Asset::DIRECT_UPLOAD_PARTS_SIGNED),
      data: {
        asset_id: @asset.id,
        parts: result[:parts],
        expires_at: result[:expires_at].iso8601
      }
    )
  rescue AssetUploads::DirectUploadService::BaseError => e
    render_json_response(status_code: e.status_code, message: e.message, error: e.message)
  rescue StorageService::Error => e
    Rails.error.report(e)
    message = asset_message(MessageService::Asset::STORAGE_UPLOAD_FAILED)
    render_json_response(status_code: 500, message: message, error: message)
  end

  # POST /.../assets/uploads/:id/complete
  def create_complete
    asset = AssetUploads::DirectUploadService.complete!(
      asset: @asset,
      parts: complete_params[:parts]
    )

    render_json_response(
      status_code: 200,
      message: asset_message(MessageService::Asset::DIRECT_UPLOAD_COMPLETED),
      data: AssetSerializer.record(asset),
      meta: {
        storage_details: {
          storage_key: asset.storage_key,
          bytes: asset.size_bytes,
          format: asset.extension
        }
      }
    )
  rescue AssetUploads::DirectUploadService::BaseError => e
    render_json_response(status_code: e.status_code, message: e.message, error: e.message)
  rescue StorageService::Error => e
    Rails.error.report(e)
    message = asset_message(MessageService::Asset::STORAGE_UPLOAD_FAILED)
    render_json_response(status_code: 500, message: message, error: message)
  end

  # DELETE /.../assets/uploads/:id
  def destroy
    AssetUploads::DirectUploadService.abort!(asset: @asset)
    render_json_response(
      status_code: 200,
      message: asset_message(MessageService::Asset::DIRECT_UPLOAD_ABORTED)
    )
  rescue AssetUploads::DirectUploadService::BaseError => e
    render_json_response(status_code: e.status_code, message: e.message, error: e.message)
  rescue StorageService::Error => e
    Rails.error.report(e)
    message = asset_message(MessageService::Asset::DELETE_FAILED)
    render_json_response(status_code: 500, message: message, error: message)
  end

  def permission_resource
    IamConstants::Resource::ASSETS
  end

  def permission_action
    :create
  end

  private

  def admin_upload_namespace?
    false
  end

  def init_params
    params.permit(
      :filename, :size_bytes, :content_type, :type, :title, :description,
      :assetable_type, :assetable_id, :parent_asset_id, :duration_secs
    )
  end

  def parts_params
    params.permit(part_numbers: [])
  end

  def complete_params
    params.permit(parts: [ :part_number, :etag ])
  end

  def set_asset
    @asset = Asset.find(params.permit(:id)[:id])
  rescue ActiveRecord::RecordNotFound
    render_json_response(status_code: 404, message: asset_message(MessageService::Asset::NOT_FOUND))
  end

  def resolved_public_host
    request.headers[AuthConstants::Headers::FORWARDED_HOST].presence || request.host
  end

  def asset_message(key, **options)
    MessageService::Asset.t(key, **options)
  end

  def init_payload(asset, upload)
    {
      asset: AssetSerializer.record_attributes(asset),
      upload: {
        strategy: upload[:strategy],
        upload_id: upload[:upload_id],
        storage_key: upload[:storage_key],
        content_type: upload[:content_type],
        part_size: upload[:part_size],
        total_parts: upload[:total_parts],
        parts: upload[:parts],
        expires_at: upload[:expires_at].iso8601
      }
    }
  end
end
