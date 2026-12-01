class AddFeaturedToFeedbacks < ActiveRecord::Migration[8.1]
  def change
    add_column :feedbacks, :featured, :boolean, default: false, null: false
    add_index :feedbacks, :featured
  end
end
