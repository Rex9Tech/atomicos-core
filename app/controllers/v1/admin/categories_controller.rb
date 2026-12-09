# frozen_string_literal: true

# app/controllers/v1/admin/categories_controller.rb
class V1::Admin::CategoriesController < V1::ApplicationController
  before_action :set_category, only: %i[show update discard]
  before_action :set_category_including_discarded, only: %i[undiscard destroy]

  # GET /v1/admin/categories
  def index
    filters = index_params
    discarded = filters[:discarded].to_s == "true"
    scope = discarded ? Category.with_discarded.discarded : Category.kept
    scope = scope.includes(:user)

    scope = filter_by_search(scope, filters[:search])
    scope = scope.where(user_id: filters[:user_id]) if filters[:user_id].present?

    scope = if discarded
      sort(scope, columns: SortConstants::Columns::CATEGORY, default_column: :discarded_at)
    else
      sort(scope, columns: SortConstants::Columns::CATEGORY)
    end

    pagy, records = pagy(:offset, scope, limit: filters[:limit])
    atom_counts = Atom.kept.where(category_id: records.map(&:id)).group(:category_id).count

    render_json_response(
      status_code: 200,
      message: category_message(MessageService::Category::CATEGORIES_FETCHED),
      **CategoryAdminSerializer.collection_pagy(
        records,
        pagy,
        params: { atom_counts: atom_counts }
      )
    )
  end

  # GET /v1/admin/categories/:id
  def show
    render_json_response(
      status_code: 200,
      message: category_message(MessageService::Category::CATEGORY_FETCHED),
      data: CategoryAdminSerializer.record(@category)
    )
  end

  # POST /v1/admin/categories
  def create
    category = Category.new(category_params)

    if category.save
      render_json_response(
        status_code: 201,
        message: category_message(MessageService::Category::CATEGORY_CREATED),
        data: CategoryAdminSerializer.record(category)
      )
    else
      render_json_response(
        status_code: 422,
        message: category_message(MessageService::Category::CREATE_FAILED),
        error: category.errors.full_messages.to_sentence
      )
    end
  end

  # PUT /v1/admin/categories/:id
  def update
    if @category.update(category_params)
      render_json_response(
        status_code: 200,
        message: category_message(MessageService::Category::CATEGORY_UPDATED),
        data: CategoryAdminSerializer.record(@category)
      )
    else
      render_json_response(
        status_code: 422,
        message: category_message(MessageService::Category::UPDATE_FAILED),
        error: @category.errors.full_messages.to_sentence
      )
    end
  end

  # DELETE /v1/admin/categories/:id
  def destroy
    @category.destroy!

    render_json_response(
      status_code: 200,
      message: category_message(MessageService::Category::CATEGORY_DELETED)
    )
  end

  # POST /v1/admin/categories/:id/discard
  def discard
    @category.discard!

    render_json_response(
      status_code: 200,
      message: category_message(MessageService::Category::CATEGORY_DELETED),
      data: CategoryAdminSerializer.record(@category)
    )
  end

  # POST /v1/admin/categories/:id/undiscard
  def undiscard
    @category.undiscard!

    render_json_response(
      status_code: 200,
      message: category_message(MessageService::Category::CATEGORY_UPDATED),
      data: CategoryAdminSerializer.record(@category)
    )
  end

  private

  def set_category
    @category = Category.with_discarded.includes(:user).find(category_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: category_message(MessageService::Category::CATEGORY_NOT_FOUND),
      error: category_message(MessageService::Category::CATEGORY_NOT_FOUND)
    )
  end

  def set_category_including_discarded
    @category = Category.with_discarded.find(category_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: category_message(MessageService::Category::CATEGORY_NOT_FOUND),
      error: category_message(MessageService::Category::CATEGORY_NOT_FOUND)
    )
  end

  def index_params
    params.permit(:discarded, :search, :user_id, :sort_by, :sort_order, :limit, :page)
  end

  def category_identifier_param
    params.permit(:id)[:id]
  end

  def category_params
    params.require(:category).permit(:name, :slug, :description, :position)
  end

  def filter_by_search(scope, query)
    return scope if query.blank?

    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s.strip)}%"
    scope.left_joins(:user).where(
      "categories.name ILIKE :search OR categories.slug ILIKE :search OR users.email ILIKE :search",
      search: pattern
    )
  end

  def category_message(key, **options)
    MessageService::Category.t(key, **options)
  end
end
