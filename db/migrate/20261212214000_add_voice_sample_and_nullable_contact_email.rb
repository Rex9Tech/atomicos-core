# frozen_string_literal: true

class AddVoiceSampleAndNullableContactEmail < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :voice_sample, :text
    add_column :contacts, :voice_sample, :text
    change_column_null :contacts, :email, true

    remove_index :contacts, name: "index_contacts_on_user_id_and_email"
    add_index :contacts,
              [ :user_id, :email ],
              unique: true,
              where: "email IS NOT NULL",
              name: "index_contacts_on_user_id_and_email"
  end

  def down
    remove_index :contacts, name: "index_contacts_on_user_id_and_email"
    add_index :contacts,
              [ :user_id, :email ],
              unique: true,
              name: "index_contacts_on_user_id_and_email"

    change_column_null :contacts, :email, false
    remove_column :contacts, :voice_sample
    remove_column :users, :voice_sample
  end
end
