# frozen_string_literal: true

# app/controllers/v1/contacts_controller.rb
# Workspace-scoped contacts read API for the authenticated owner so mobile/web
# clients can browse contacts and inspect every linked meeting/note/file atom.
class V1::ContactsController < V1::ApplicationController
  before_action :set_contact, only: %i[show]

  # GET /v1/contacts
  def index
    contacts = current_user.contacts.kept.includes(:linked_user).recent
    if params[:search].present?
      pattern = "%#{ActiveRecord::Base.sanitize_sql_like(params[:search].to_s.strip)}%"
      contacts = contacts.where("contacts.display_name ILIKE ? OR contacts.email ILIKE ?", pattern, pattern)
    end

    contact_ids = contacts.map(&:id)
    atom_counts = AtomContact.kept
                             .joins(:atom)
                             .where(contact_id: contact_ids, atoms: { discarded_at: nil })
                             .group(:contact_id)
                             .count

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::CONTACTS_FETCHED),
      data: contacts.map { |contact| serialize_contact(contact, atoms_count: atom_counts.fetch(contact.id, 0)) }
    )
  end

  # GET /v1/contacts/:id
  def show
    linked_atoms = @contact.atoms
                           .kept
                           .includes(:category, :atom_contacts)
                           .order(Arel.sql("COALESCE(atoms.meeting_started_at, atoms.created_at) DESC"))
                           .limit(100)

    payload = serialize_contact(@contact, atoms_count: linked_atoms.size).merge(
      atoms: linked_atoms.map do |atom|
        {
          id: atom.id,
          title: atom.title,
          source: atom.source,
          status: atom.status,
          duration_secs: atom.duration_secs,
          meeting_started_at: atom.meeting_started_at&.iso8601,
          created_at: atom.created_at.iso8601,
          category_id: atom.category_id,
          space_name: atom.category&.name
        }
      end
    )

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::CONTACT_FETCHED),
      data: payload
    )
  end

  private

  def set_contact
    @contact = current_user.contacts.kept.includes(:linked_user).find_by(id: params[:id])
    return if @contact.present?

    render_json_response(
      status_code: 404,
      message: contact_message(MessageService::Contact::CONTACT_NOT_FOUND)
    )
  end

  def contact_message(key, **options)
    MessageService::Contact.t(key, **options)
  end

  def serialize_contact(contact, atoms_count:)
    {
      id: contact.id,
      display_name: contact.resolved_display_name,
      email: contact.email,
      avatar_url: contact.resolved_avatar_url,
      linked: contact.linked?,
      has_voice_profile: contact.has_voice_profile?,
      last_met_at: contact.last_met_at&.iso8601,
      atoms_count: atoms_count
    }
  end
end
