# app/jobs/media/compress_image_job.rb

module Media
  class CompressImageJob < ApplicationJob
    queue_as :media

    retry_on MediaService::Error, wait: :polynomially_longer, attempts: 3
    retry_on StorageService::Error, wait: :polynomially_longer, attempts: 3
    discard_on ActiveRecord::RecordNotFound

    def perform(asset_id:)
      @asset = Asset.find(asset_id)
      return if @asset.optimal? || @asset.max_compressed?

      @asset.mark_processing!
      broadcast_status_change(MediaConstants::Status::PROCESSING)

      input_path = download_from_storage
      original_bytes = File.size(input_path)
      compressed_path = MediaService::ImageCompressor.compress(input_path)
      compressed_bytes = File.size(compressed_path)

      if compressed_bytes >= original_bytes
        # Compressed file is not smaller - original file is already optimal!
        Rails.logger.info("[CompressImageJob] Original (#{original_bytes} bytes) already optimal (compressed: #{compressed_bytes} bytes). Marking optimal immediately.")
        @asset.mark_optimal!
        broadcast_status_change(MediaConstants::Status::OPTIMAL)
        return
      end

      reduction_ratio = (original_bytes - compressed_bytes).to_f / original_bytes
      reupload_compressed(compressed_path)
      finalize_asset(compressed_path)
      Rails.logger.info("[CompressImageJob] Compressed #{original_bytes} -> #{compressed_bytes} bytes for asset #{asset_id} (#{(reduction_ratio * 100).round(1)}% reduction)")

      # If reduction is negligible (below threshold), mark optimal immediately - no cache needed
      if reduction_ratio < MediaConstants::MIN_REDUCTION_THRESHOLD
        Rails.logger.info("[CompressImageJob] Asset #{asset_id} reduction (#{(reduction_ratio * 100).round(1)}%) below threshold. Marking optimal immediately.")
        @asset.mark_optimal!
        broadcast_status_change(MediaConstants::Status::OPTIMAL)
        return
      end

      # Meaningful reduction achieved - check pass count fallback
      count = @asset.increment_compression_count!

      if count >= MediaConstants.max_compression_passes
        @asset.mark_optimal!
        broadcast_status_change(MediaConstants::Status::OPTIMAL)
      else
        @asset.mark_ready!
        broadcast_status_change(MediaConstants::Status::READY)
      end

      Rails.logger.info("[CompressImageJob] Completed for asset #{asset_id} (pass #{count}/#{MediaConstants.max_compression_passes})")
    rescue StandardError => e
      @asset&.mark_failed! if @asset&.persisted?
      broadcast_status_change(MediaConstants::Status::FAILED)
      Rails.logger.error("[CompressImageJob] Failed for asset #{asset_id}: #{e.message}")
      raise
    ensure
      cleanup_temp_files
    end

    private

    def broadcast_status_change(status)
      return unless @asset

      event_type = case status
      when MediaConstants::Status::READY, MediaConstants::Status::OPTIMAL
                     MediaConstants::SocketEvent::ASSET_COMPRESSED
      when MediaConstants::Status::FAILED
                     MediaConstants::SocketEvent::ASSET_COMPRESSION_FAILED
      else
                     MediaConstants::SocketEvent::ASSET_COMPRESSING
      end

      payload = {
        type: event_type,
        asset_id: @asset.id,
        status: status,
        size_bytes: @asset.size_bytes,
        url: @asset.url
      }

      asset_title = safe_notification_title
      msg = if asset_title.present?
        key = case status
        when MediaConstants::Status::READY then MessageService::Admin::Asset::COMPRESSION_COMPLETED
        when MediaConstants::Status::OPTIMAL then MessageService::Admin::Asset::COMPRESSION_OPTIMAL
        when MediaConstants::Status::FAILED then MessageService::Admin::Asset::COMPRESSION_FAILED
        else MessageService::Admin::Asset::COMPRESSION_IN_PROGRESS
        end
        MessageService::Admin::Asset.t(key, name: asset_title)
      else
        key = case status
        when MediaConstants::Status::READY then MessageService::Admin::Asset::COMPRESSION_COMPLETED_UNTITLED
        when MediaConstants::Status::OPTIMAL then MessageService::Admin::Asset::COMPRESSION_ALREADY_OPTIMAL
        when MediaConstants::Status::FAILED then MessageService::Admin::Asset::COMPRESSION_FAILED_UNTITLED
        else MessageService::Admin::Asset::COMPRESSION_IN_PROGRESS_UNTITLED
        end
        MessageService::Admin::Asset.t(key)
      end

      user_id = @asset.created_by_id.presence || @asset.updated_by_id.presence
      if user_id.present?
        SocketService::Client.broadcast(user_id: user_id, message: msg, data: payload)
      end
    rescue => e
      Rails.logger.error("[CompressImageJob] Broadcast error for asset #{@asset.id}: #{e.message}")
    end

    def safe_notification_title
      raw = @asset.title.to_s.strip
      return nil if raw.blank?
      return nil if raw == @asset.name.to_s.strip
      return nil if raw.include?("/") || raw.match?(/\.[a-z0-9]{2,5}\z/i)
      return nil if raw.match?(/\Aimage_picker_/i) || raw.match?(/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/i)

      raw
    end

    def download_from_storage
      require "tempfile"

      ext = @asset.extension.present? ? ".#{@asset.extension}" : ".jpg"
      @temp_dir = Dir.mktmpdir("media_compress")
      input_path = File.join(@temp_dir, "input#{ext}")

      StorageService::Client.download(@asset.storage_key, input_path)

      Rails.logger.info("[CompressImageJob] Downloaded #{File.size(input_path)} bytes to #{input_path}")
      input_path
    end

    def reupload_compressed(compressed_path)
      result = StorageService::Client.upload(
        compressed_path,
        storage_key: @asset.storage_key,
        folder: File.dirname(@asset.storage_key.to_s).presence || "admin_uploads/image",
        resource_type: "image",
        overwrite: true
      )

      @upload_result = result
    end

    def finalize_asset(compressed_path)
      @asset.update!(
        url: @upload_result[:url],
        size_bytes: @upload_result[:bytes] || File.size(compressed_path),
        status: MediaConstants::Status::READY
      )
    end

    def cleanup_temp_files
      FileUtils.rm_rf(@temp_dir) if @temp_dir && Dir.exist?(@temp_dir)
    end
  end
end
