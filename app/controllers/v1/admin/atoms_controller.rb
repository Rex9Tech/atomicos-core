# frozen_string_literal: true

# app/controllers/v1/admin/atoms_controller.rb
class V1::Admin::AtomsController < V1::ApplicationController
  before_action :set_atom, only: %i[show update discard]
  before_action :set_atom_including_discarded, only: %i[undiscard destroy]

  # GET /v1/admin/atoms
  def index
    filters = index_params
    discarded = filters[:discarded].to_s == "true"
    scope = discarded ? Atom.with_discarded.discarded : Atom.kept
    scope = scope.includes(:user, :category)

    scope = filter_by_search(scope, filters[:search])
    scope = scope.where(status: filters[:status]) if filters[:status].present?
    scope = scope.where(source: filters[:source]) if filters[:source].present?
    scope = scope.where(user_id: filters[:user_id]) if filters[:user_id].present?
    scope = scope.where(category_id: filters[:category_id]) if filters[:category_id].present?

    if filters[:shared].present?
      scope = filters[:shared].to_s == "true" ? scope.where.not(share_token: nil) : scope.where(share_token: nil)
    end

    scope = if discarded
      sort(scope, columns: SortConstants::Columns::ATOM, default_column: :discarded_at)
    else
      sort(scope, columns: SortConstants::Columns::ATOM)
    end

    pagy, records = pagy(:offset, scope, limit: filters[:limit])
    atom_ids = records.map(&:id)
    asset_counts = Asset.where(assetable_type: "Atom", assetable_id: atom_ids).group(:assetable_id).count
    transcript_counts = Recording::Transcript.kept.where(atom_id: atom_ids).group(:atom_id).count
    recording_ids = Recording.kept.where(atom_id: atom_ids).pluck(:atom_id, :id).to_h

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOMS_FETCHED),
      **AtomAdminSerializer.collection_pagy(
        records,
        pagy,
        params: {
          asset_counts: asset_counts,
          transcript_counts: transcript_counts,
          recording_ids: recording_ids
        }
      )
    )
  end

  # GET /v1/admin/atoms/:id
  def show
    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_FETCHED),
      data: AtomAdminSerializer.record(@atom, params: { include_detail: true })
    )
  end

  # POST /v1/admin/atoms
  def create
    attrs = atom_create_params
    target_user = attrs[:user_id].present? ? User.find_by(id: attrs.delete(:user_id)) : current_user
    if target_user.nil?
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::CREATE_FAILED),
        error: atom_message(MessageService::Atom::CREATE_FAILED)
      )
      return
    end

    atom = target_user.atoms.new(
      attrs.reverse_merge(
        source: AtomConstants::Source::NOTE,
        status: AtomConstants::Status::COMPLETED
      )
    )

    if atom.save
      render_json_response(
        status_code: 201,
        message: atom_message(MessageService::Atom::ATOM_CREATED),
        data: AtomAdminSerializer.record(atom, params: { include_detail: true })
      )
    else
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::CREATE_FAILED),
        error: atom.errors.full_messages.to_sentence
      )
    end
  end

  # PUT /v1/admin/atoms/:id
  def update
    attrs = atom_update_params
    revoke_share = ActiveModel::Type::Boolean.new.cast(attrs.delete(:revoke_share))
    if revoke_share
      attrs[:share_token] = nil
      attrs[:shared_at] = nil
    end

    if @atom.update(attrs)
      render_json_response(
        status_code: 200,
        message: atom_message(MessageService::Atom::ATOM_UPDATED),
        data: AtomAdminSerializer.record(@atom, params: { include_detail: true })
      )
    else
      render_json_response(
        status_code: 422,
        message: atom_message(MessageService::Atom::UPDATE_FAILED),
        error: @atom.errors.full_messages.to_sentence
      )
    end
  end

  # POST /v1/admin/atoms/:id/discard
  def discard
    @atom.discard!

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_DELETED),
      data: AtomAdminSerializer.record(@atom)
    )
  end

  # POST /v1/admin/atoms/:id/undiscard
  def undiscard
    @atom.undiscard!

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_UPDATED),
      data: AtomAdminSerializer.record(@atom)
    )
  end

  # DELETE /v1/admin/atoms/:id
  def destroy
    @atom.destroy!

    render_json_response(
      status_code: 200,
      message: atom_message(MessageService::Atom::ATOM_DELETED)
    )
  end

  private

  def set_atom
    @atom = Atom.with_discarded.includes(:user, :category, :recording, :assets).find(atom_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: atom_message(MessageService::Atom::ATOM_NOT_FOUND),
      error: atom_message(MessageService::Atom::ATOM_NOT_FOUND)
    )
  end

  def set_atom_including_discarded
    @atom = Atom.with_discarded.find(atom_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: atom_message(MessageService::Atom::ATOM_NOT_FOUND),
      error: atom_message(MessageService::Atom::ATOM_NOT_FOUND)
    )
  end

  def index_params
    params.permit(:discarded, :search, :status, :source, :user_id, :category_id, :shared, :sort_by, :sort_order, :limit, :page)
  end

  def atom_identifier_param
    params.permit(:id)[:id]
  end

  def atom_create_params
    params.require(:atom).permit(
      :title, :source, :status, :recording_status,
      :category_id, :user_id, :note, keywords: []
    )
  end

  def atom_update_params
    params.require(:atom).permit(
      :title, :source, :status, :recording_status,
      :category_id, :note, :revoke_share, keywords: []
    )
  end

  def filter_by_search(scope, query)
    return scope if query.blank?

    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s.strip)}%"
    scope.left_joins(:user).where(
      "atoms.title ILIKE :search OR users.email ILIKE :search OR users.name ILIKE :search",
      search: pattern
    )
  end

  def atom_message(key, **options)
    MessageService::Atom.t(key, **options)
  end
end
