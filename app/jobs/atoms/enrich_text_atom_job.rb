# frozen_string_literal: true

# app/jobs/atoms/enrich_text_atom_job.rb
#
# Runs AI summarization and structured reminder/smart-note extraction for
# note and shared-text atoms asynchronously so every text capture receives the
# same proposed reminders, smart notes, and summary insights as meetings and files.
class Atoms::EnrichTextAtomJob < ApplicationJob
  LOG_PREFIX = "[ATOM-ENRICH]".freeze

  queue_as :ai

  retry_on StandardError, wait: 30.seconds, attempts: 3 do |job, _error|
    atom = Atom.find_by(id: job.arguments.first)
    if atom.present? && atom.status == AtomConstants::Status::PROCESSING
      atom.update(status: AtomConstants::Status::COMPLETED)
      ActionCable.server.broadcast(
        "user_#{atom.user_id}",
        {
          data: {
            type: NotificationConstants::NotificationType::ATOM_UPDATED,
            atom_id: atom.id,
            silent: true
          }
        }
      )
    end
  end

  def perform(atom_id, locale = nil)
    atom = Atom.find_by(id: atom_id)
    return if atom.nil?

    source_text = atom.note.to_s.strip
    attachment_texts = atom.assets.kept.filter_map do |asset|
      content = asset.extracted_text.to_s.strip
      next if content.blank?

      label = Asset.clean_title(asset.title.presence || asset.name, type: asset.type, format: asset.format, storage_key: asset.storage_key)
      "[Attached file: #{label}]\n#{content.truncate(8_000)}"
    end
    combined_input = [ source_text.presence, attachment_texts.presence&.join("\n\n") ].compact.join("\n\n")
    if combined_input.blank?
      finalize_without_ai!(atom)
      return
    end

    unless CreditsService.sufficient_credits?(atom.user)
      finalize_without_ai!(atom)
      return
    end

    effective_locale = locale.presence || atom.metadata&.locale.presence

    result = Ai::RunService.execute_summarize(
      user: atom.user,
      text: combined_input,
      locale: effective_locale,
      timezone: atom.metadata.timezone,
      user_notes: nil,
      atom: atom,
      metadata: {
        AiConstants::RequestMetadata::ATOM_ID => atom.id,
        AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::NOTE_ENRICH
      }
    )
    summary = Ai::Providers::Client.text_from(result).to_s.strip
    if summary.blank?
      raise "empty enrich response: #{result[:error].presence || 'no response'}"
    end

    parsed = Ai::SummaryParser.parse_for_atom(summary, atom)
    merged_reminders = merge_proposed_reminders(atom.metadata.reminders, parsed.reminders)

    atom.metadata.failure_reason = nil
    atom.metadata.reminders = merged_reminders if merged_reminders.any?
    atom.metadata.smart_notes = parsed.smart_notes if parsed.smart_notes.any?

    updates = {
      status: AtomConstants::Status::COMPLETED,
      metadata: atom.metadata,
      keywords: parsed.keywords.presence || atom.keywords,
      entities: parsed.entities.presence || atom.entities
    }
    if atom.summary_blocks.blank? && parsed.text.present?
      updates[:summary_blocks] = [
        {
          AtomConstants::SummaryBlockKey::TYPE => AtomConstants::SummaryBlockType::SUMMARY,
          AtomConstants::SummaryBlockKey::TEXT => parsed.text
        }
      ]
    end
    default_prefix = source_text.truncate(50)
    if parsed.title.present? && (atom.title.blank? || atom.title == default_prefix)
      updates[:title] = parsed.title
    end

    atom.update!(updates)
    people = Array(updates[:entities]&.dig("people"))
    Contacts::SyncService.link_named_people!(atom: atom, names: people)
    NotificationService::Center.atom_ready(
      atom,
      locale: effective_locale,
      operation_id: "atom_enrich:#{atom.id}",
      notify_when_no_reminders: false
    )
  end

  private

  def finalize_without_ai!(atom)
    return unless atom.status == AtomConstants::Status::PROCESSING

    atom.update!(status: AtomConstants::Status::COMPLETED)
    broadcast_atom_updated(atom)
  end

  def merge_proposed_reminders(existing_raw, parsed_raw)
    existing = Array(existing_raw).filter_map { |item| item.is_a?(Hash) ? item : nil }
    parsed = Array(parsed_raw).filter_map { |item| item.is_a?(Hash) ? item : nil }
    return existing if parsed.empty?
    return parsed if existing.empty?

    parsed_by_key = {}
    parsed.each do |item|
      key = item[AtomConstants::ReminderKey::TITLE].to_s.strip.downcase
      parsed_by_key[key] ||= item if key.present?
    end

    merged = existing.map do |item|
      key = item[AtomConstants::ReminderKey::TITLE].to_s.strip.downcase
      replacement = parsed_by_key.delete(key)
      replacement ? item.merge(replacement) : item
    end
    merged.concat(parsed_by_key.values)
    merged.first(25)
  end

  def broadcast_atom_updated(atom)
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
