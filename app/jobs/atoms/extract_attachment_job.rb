# frozen_string_literal: true

# app/jobs/atoms/extract_attachment_job.rb
#
# Extracts readable text (native parser or Gemini Vision OCR) from PDF, office,
# text, and image files attached to an existing meeting or note atom so Ask
# AtomicOS and AI workflows can read every uploaded supporting file.
class Atoms::ExtractAttachmentJob < ApplicationJob
  LOG_PREFIX = "[ATOM-ATTACHMENT]".freeze
  EXTRACTABLE_FORMATS = [
    AssetConstants::AssetFormat::DOC,
    AssetConstants::AssetFormat::IMAGE
  ].freeze

  queue_as :media

  retry_on StandardError, wait: 15.seconds, attempts: 3 do |job, error|
    Rails.error.report(error)
    Rails.logger.error("#{LOG_PREFIX} Gave up extracting asset #{job.arguments.first}: #{error.message}")
  end
  discard_on ActiveRecord::RecordNotFound

  def perform(asset_id, atom_id = nil)
    asset = Asset.find_by(id: asset_id)
    return if asset.nil? || asset.extracted_text.present?
    return unless asset.format.to_s.in?(EXTRACTABLE_FORMATS)

    atom = atom_id.present? ? Atom.kept.find_by(id: atom_id) : (asset.assetable if asset.assetable.is_a?(Atom))
    text = Atoms::ProcessAssetContentJob.extract_document_text(asset, atom: atom)
    return if text.blank?

    asset.update!(extracted_text: text)
    if atom.present?
      atom.save! if atom.changed?
      SocketService::Client.broadcast(
        user_id: atom.user_id,
        message: "",
        data: {
          type: NotificationConstants::NotificationType::ATOM_UPDATED,
          atom_id: atom.id,
          silent: true
        }
      )
    end
  end
end
