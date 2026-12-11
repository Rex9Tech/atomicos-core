# frozen_string_literal: true

# app/controllers/v1/admin/contacts_controller.rb
class V1::Admin::ContactsController < V1::ApplicationController
  before_action :set_contact, only: %i[show update discard]
  before_action :set_contact_including_discarded, only: %i[undiscard destroy]

  # GET /v1/admin/contacts
  def index
    filters = index_params
    discarded = filters[:discarded].to_s == "true"
    scope = discarded ? Contact.with_discarded.discarded : Contact.kept
    scope = scope.includes(:user, :linked_user)

    scope = filter_by_search(scope, filters[:search])
    scope = scope.where(user_id: filters[:user_id]) if filters[:user_id].present?

    if filters[:linked].present?
      scope = filters[:linked].to_s == "true" ? scope.where.not(linked_user_id: nil) : scope.where(linked_user_id: nil)
    end

    scope = if discarded
      sort(scope, columns: SortConstants::Columns::CONTACT, default_column: :discarded_at)
    else
      sort(scope, columns: SortConstants::Columns::CONTACT)
    end

    pagy, records = pagy(:offset, scope, limit: filters[:limit])
    atom_counts = AtomContact.kept.where(contact_id: records.map(&:id)).group(:contact_id).count

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::CONTACTS_FETCHED),
      **ContactAdminSerializer.collection_pagy(
        records,
        pagy,
        params: { atom_counts: atom_counts }
      )
    )
  end

  # GET /v1/admin/contacts/:id
  def show
    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::CONTACT_FETCHED),
      data: ContactAdminSerializer.record(@contact, params: { include_detail: true })
    )
  end

  # POST /v1/admin/contacts
  def create
    attrs = contact_create_params
    target_user = attrs[:user_id].present? ? User.find_by(id: attrs.delete(:user_id)) : current_user
    if target_user.nil?
      render_json_response(
        status_code: 422,
        message: contact_message(MessageService::Contact::CREATE_FAILED),
        error: contact_message(MessageService::Contact::CREATE_FAILED)
      )
      return
    end

    if attrs[:linked_user_id].blank? && attrs[:email].present?
      normalized_email = attrs[:email].to_s.strip.downcase
      linked = User.kept.where.not(confirmed_at: nil).find_by("LOWER(email) = ?", normalized_email)
      attrs[:linked_user_id] = linked.id if linked
    end

    contact = target_user.contacts.new(attrs)

    if contact.save
      render_json_response(
        status_code: 201,
        message: contact_message(MessageService::Contact::CONTACT_CREATED),
        data: ContactAdminSerializer.record(contact, params: { include_detail: true })
      )
    else
      render_json_response(
        status_code: 422,
        message: contact_message(MessageService::Contact::CREATE_FAILED),
        error: contact.errors.full_messages.to_sentence
      )
    end
  end

  # PUT /v1/admin/contacts/:id
  def update
    if @contact.update(contact_update_params)
      render_json_response(
        status_code: 200,
        message: contact_message(MessageService::Contact::CONTACT_UPDATED),
        data: ContactAdminSerializer.record(@contact, params: { include_detail: true })
      )
    else
      render_json_response(
        status_code: 422,
        message: contact_message(MessageService::Contact::UPDATE_FAILED),
        error: @contact.errors.full_messages.to_sentence
      )
    end
  end

  # DELETE /v1/admin/contacts/:id
  def destroy
    @contact.destroy!

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::CONTACT_DELETED)
    )
  end

  # POST /v1/admin/contacts/:id/discard
  def discard
    @contact.discard!

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::CONTACT_DELETED),
      data: ContactAdminSerializer.record(@contact)
    )
  end

  # POST /v1/admin/contacts/:id/undiscard
  def undiscard
    @contact.undiscard!

    render_json_response(
      status_code: 200,
      message: contact_message(MessageService::Contact::CONTACT_UPDATED),
      data: ContactAdminSerializer.record(@contact)
    )
  end

  private

  def set_contact
    @contact = Contact.with_discarded.includes(:user, :linked_user).find(contact_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: contact_message(MessageService::Contact::CONTACT_NOT_FOUND),
      error: contact_message(MessageService::Contact::CONTACT_NOT_FOUND)
    )
  end

  def set_contact_including_discarded
    @contact = Contact.with_discarded.find(contact_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: contact_message(MessageService::Contact::CONTACT_NOT_FOUND),
      error: contact_message(MessageService::Contact::CONTACT_NOT_FOUND)
    )
  end

  def index_params
    params.permit(:discarded, :search, :user_id, :linked, :sort_by, :sort_order, :limit, :page)
  end

  def contact_identifier_param
    params.permit(:id)[:id]
  end

  def contact_create_params
    params.require(:contact).permit(:user_id, :email, :display_name, :linked_user_id, :last_met_at)
  end

  def contact_update_params
    params.require(:contact).permit(:email, :display_name, :linked_user_id, :last_met_at)
  end

  def filter_by_search(scope, query)
    return scope if query.blank?

    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s.strip)}%"
    scope.left_joins(:user).where(
      "contacts.email ILIKE :search OR contacts.display_name ILIKE :search OR users.email ILIKE :search OR users.name ILIKE :search",
      search: pattern
    )
  end

  def contact_message(key, **options)
    MessageService::Contact.t(key, **options)
  end
end
