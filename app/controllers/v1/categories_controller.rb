# app/controllers/v1/categories_controller.rb

# Personal atom-category taxonomy - every user manages their OWN list.
# Superadmins inspect records via /admin/categories; V1::Admin::CategoriesController is retained unmounted for future Client Admin Panel oversight.
class V1::CategoriesController < V1::ApplicationController
  before_action :set_category, only: %i[update destroy]

  # GET /v1/categories
  def index
    filters = index_params
    categories = current_user.categories.ordered
    if filters[:search].present?
      pattern = "%#{ActiveRecord::Base.sanitize_sql_like(filters[:search].to_s.strip)}%"
      categories = categories.where("categories.name ILIKE ?", pattern)
    end

    general_id = current_user.general_category&.id
    raw_room_counts = Chat::Room.kept.where(user_id: current_user.id).group(:category_id).count
    room_counts = raw_room_counts.dup
    if general_id.present?
      room_counts[general_id] = room_counts.fetch(general_id, 0) + room_counts.fetch(nil, 0)
    end

    if filters[:page].present? || filters[:limit].present?
      pagy, records = pagy(:offset, categories, limit: filters[:limit])
      atom_counts = Atom.kept.where(category_id: records.map(&:id)).group(:category_id).count
      render_json_response(
        status_code: 200,
        message: category_message(MessageService::Category::CATEGORIES_FETCHED),
        **CategorySerializer.collection_pagy(records, pagy, params: { atom_counts: atom_counts, room_counts: room_counts })
      )
      return
    end

    atom_counts = Atom.kept.where(category_id: categories.select(:id)).group(:category_id).count

    render_json_response(
      status_code: 200,
      message: category_message(MessageService::Category::CATEGORIES_FETCHED),
      data: CategorySerializer.new(
        categories,
        params: { atom_counts: atom_counts, room_counts: room_counts }
      ).serializable_hash[:data]
    )
  end

  # POST /v1/categories
  def create
    category = current_user.categories.new(category_params)

    if category.save
      render_json_response(
        status_code: 201,
        message: category_message(MessageService::Category::CATEGORY_CREATED),
        data: { category: category_payload(category) }
      )
    else
      render_json_response(
        status_code: 422,
        message: category_message(MessageService::Category::CREATE_FAILED),
        error: category.errors.full_messages.to_sentence
      )
    end
  end

  # PATCH/PUT /v1/categories/:id
  def update
    if @category.update(category_params)
      render_json_response(
        status_code: 200,
        message: category_message(MessageService::Category::CATEGORY_UPDATED),
        data: { category: category_payload(@category) }
      )
    else
      render_json_response(
        status_code: 422,
        message: category_message(MessageService::Category::UPDATE_FAILED),
        error: @category.errors.full_messages.to_sentence
      )
    end
  end

  # DELETE /v1/categories/:id (soft discard - atoms keep their content)
  def destroy
    @category.discard!

    render_json_response(
      status_code: 200,
      message: category_message(MessageService::Category::CATEGORY_DELETED)
    )
  end

  private

  def set_category
    @category = current_user.categories.find(category_identifier_param)
  rescue ActiveRecord::RecordNotFound
    render_json_response(
      status_code: 404,
      message: category_message(MessageService::Category::CATEGORY_NOT_FOUND)
    )
  end

  def index_params
    params.permit(:search, :page, :limit)
  end

  def category_identifier_param
    params.permit(:id)[:id]
  end

  def category_params
    params.require(:category).permit(:name, :slug, :description, :position)
  end

  def category_payload(category)
    CategorySerializer.new(category).serializable_hash[:data][:attributes]
  end

  def category_message(key, **options)
    MessageService::Category.t(key, **options)
  end
end
