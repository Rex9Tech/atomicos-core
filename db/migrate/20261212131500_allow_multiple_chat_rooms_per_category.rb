class AllowMultipleChatRoomsPerCategory < ActiveRecord::Migration[8.1]
  def change
    remove_index :chat_rooms,
                 name: "index_chat_rooms_on_user_and_category_unique",
                 column: [ :user_id, :category_id ],
                 unique: true,
                 where: "((category_id IS NOT NULL) AND (discarded_at IS NULL))"

    add_index :chat_rooms,
              [ :user_id, :category_id ],
              name: "index_chat_rooms_on_user_id_and_category_id"
  end
end
