# app/serializers/category_serializer.rb

class CategorySerializer < ApplicationSerializer
  attributes :id, :name, :slug, :description, :position, :created_at, :updated_at

  # Kept atoms inside this molecule - uses precomputed counts when supplied to avoid N+1.
  attribute :atoms_count do |category, params|
    counts = params && params[:atom_counts]
    counts ? counts.fetch(category.id, 0) : category.atoms.count
  end
end
