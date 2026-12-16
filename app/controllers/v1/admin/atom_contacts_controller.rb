# frozen_string_literal: true

# app/controllers/v1/admin/atom_contacts_controller.rb
class V1::Admin::AtomContactsController < V1::ApplicationController
  before_action :set_atom_contact, only: %i[show update discard]
  before_action :set_atom_contact_including_discarded, only: %i[undiscard destroy]

  # GET /v1/admin/atom_contacts
  def index
    filters = index_params
    discarded = filters[:discarded].to_s == "true"
    scope = discarded ? AtomContact.with_discarded.discarded : AtomContact.kept
    scope = scope.includes(atom: :user, contact: :linked_user)

    scope = filter_by_search(scope, filters[:search])
    scope = scope.where(atom_id: filters[:atom_id]) if filters[:atom_id].present?
    scope = scope.where(contact_id: filters[:contact_id]) if filters[:contact_id].present?
    scope = scope.where(source: filters[:source]) if filters[:source].present?
    scope = scope.where(rsvp_status: filters[:rsvp_status]) if filters[:rsvp_status].present?

    scope = if discarded
      sort(scope, columns: SortConstants::Columns::ATOM_CONTACT, default_column: :discarded_at)
    else
      sort(scope, columns: SortConstants::Columns::ATOM_CONTACT)
    end

    pagy, records = pagy(:offset, scope, limit: filters[:limit])

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::ATOM_CONTACTS_FETCHED),
      **AtomContactAdminSerializer.collection_pagy(records, pagy)
    )
  end

  # GET /v1/admin/atom_contacts/:id
  def show
    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::ATOM_CONTACT_FETCHED),
      data: AtomContactAdminSerializer.record(@atom_contact, params: { include_detail: true })
    )
  end

  # POST /v1/admin/atom_contacts
  def create
    atom_contact = AtomContact.new(atom_contact_create_params)

    if atom_contact.save
      render_json_response(
        status_code: 201,
        message: contact_message(MessageService::Contact::ATOM_CONTACT_CREATED),
        data: AtomContactAdminSerializer.record(atom_contact)
      )
    else
      render_json_response(
        status_code: 422,
        message: contact_message(MessageService::Contact::CREATE_FAILED),
        error: atom_contact.errors.full_messages.to_sentence
      )
    end
  end

  # PUT /v1/admin/atom_contacts/:id
  def update
    if @atom_contact.update(atom_contact_update_params)
      render_json_response(
        status_code: 200,
        message: contact_message(MessageService::Contact::ATOM_CONTACT_UPDATED),
        data: AtomContactAdminSerializer.record(@atom_contact)
      )
    else
      render_json_response(
        status_code: 422,
        message: contact_message(MessageService::Contact::UPDATE_FAILED),
        error: @atom_contact.errors.full_messages.to_sentence
      )
    end
  end

  # DELETE /v1/admin/atom_contacts/:id
  def destroy
    @atom_contact.destroy!

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::ATOM_CONTACT_DELETED)
    )
  end

  # POST /v1/admin/atom_contacts/:id/discard
  def discard
    @atom_contact.discard!

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::ATOM_CONTACT_DELETED),
      data: AtomContactAdminSerializer.record(@atom_contact)
    )
  end

  # POST /v1/admin/atom_contacts/:id/undiscard
  def undiscard
    @atom_contact.undiscard!

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::ATOM_CONTACT_UPDATED),
      data: AtomContactAdminSerializer.record(@atom_contact)
    )
  end

  private

  def set_atom_contact
    @atom_contact = AtomContact.with_discarded.includes(atom: :user, contact: :linked_user).find(atom_contact_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: contact_message(MessageService::Contact::ATOM_CONTACT_NOT_FOUND),
      error: contact_message(MessageService::Contact::ATOM_CONTACT_NOT_FOUND)
    )
  end

  def set_atom_contact_including_discarded
    @atom_contact = AtomContact.with_discarded.find(atom_contact_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: contact_message(MessageService::Contact::ATOM_CONTACT_NOT_FOUND),
      error: contact_message(MessageService::Contact::ATOM_CONTACT_NOT_FOUND)
    )
  end

  def index_params
    params.permit(:discarded, :search, :atom_id, :contact_id, :source, :rsvp_status, :sort_by, :sort_order, :limit, :page)
  end

  def atom_contact_identifier_param
    params.permit(:id)[:id]
  end

  def atom_contact_create_params
    params.require(:atom_contact).permit(:atom_id, :contact_id, :source, :rsvp_status, :speaker_label)
  end

  def atom_contact_update_params
    params.require(:atom_contact).permit(:source, :rsvp_status, :speaker_label)
  end

  def filter_by_search(scope, query)
    return scope if query.blank?

    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s.strip)}%"
    scope.left_joins(:atom, :contact).where(
      "atoms.title ILIKE :search OR contacts.email ILIKE :search OR contacts.display_name ILIKE :search OR atom_contacts.speaker_label ILIKE :search",
      search: pattern
    )
  end

  def contact_message(key, **options)
    MessageService::Contact.t(key, **options)
  end
end
