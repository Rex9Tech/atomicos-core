# app/serializers/category_serializer.rb

class CategorySerializer < ApplicationSerializer
  attributes :id, :name, :slug, :description, :position, :created_at, :updated_at

  attribute :is_general do |category|
    category.general?
  end

  # Kept atoms inside this Space - uses precomputed counts when supplied to avoid N+1.
  attribute :atoms_count do |category, params|
    counts = params && params[:atom_counts]
    counts ? counts.fetch(category.id, 0) : category.atoms.count
  end

  # Active chat rooms routed to this Space (General includes unassigned chats).
  attribute :rooms_count do |category, params|
    counts = params && params[:room_counts]
    counts ? counts.fetch(category.id, 0) : category.rooms.kept.count
  end
end
