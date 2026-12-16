# frozen_string_literal: true

require "net/http"

# app/jobs/atoms/learn_speaker_voice_job.rb
# Extracts a short, compact reference voice clip from an atom's audio recording
# and saves it onto the owning User or Contact so future meetings recognize them
# by voice tone/pitch automatically.
class Atoms::LearnSpeakerVoiceJob < ApplicationJob
  LOG_PREFIX = "[LEARN-VOICE]".freeze

  queue_as :media

  def perform(atom_id, speaker_label, target_type, target_id)
    atom = Atom.find_by(id: atom_id)
    return if atom.nil? || atom.transcript_segments.blank?

    target = resolve_target(atom, target_type, target_id)
    return if target.nil?

    asset = atom.assets
                .where(format: AssetConstants::AssetFormat::AUDIO)
                .where.not(type: AssetConstants::AssetType::ATTACHMENT)
                .order(created_at: :desc)
                .first
    return if asset.nil? || asset.url.blank?

    bytes = download(asset.url)
    return if bytes.blank?

    sample = SpeechService::VoiceSampleService.extract_from_audio_bytes(
      bytes: bytes,
      segments: atom.transcript_segments,
      speaker: speaker_label
    )
    return if sample.blank?

    target.update!(voice_sample: sample)
    Rails.logger.info("#{LOG_PREFIX} enrolled voice sample for #{target_type}=#{target.id} from atom=#{atom.id}")
  rescue ActiveRecord::RecordNotFound
    nil
  end

  private

  def resolve_target(atom, target_type, target_id)
    case target_type.to_s
    when SpeechConstants::VoiceTarget::USER
      user = User.kept.find_by(id: target_id)
      user&.id == atom.user_id ? user : nil
    when SpeechConstants::VoiceTarget::CONTACT
      atom.user&.contacts&.kept&.find_by(id: target_id)
    end
  end

  def download(url)
    uri = URI.parse(url.to_s)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 20
    http.read_timeout = 180

    response = http.request(Net::HTTP::Get.new(uri.request_uri))
    response.code.to_i == 200 ? response.body.to_s.b : nil
  rescue StandardError => e
    Rails.logger.warn("#{LOG_PREFIX} download failed: #{e.message}")
    nil
  end
end
