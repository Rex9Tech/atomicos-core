# frozen_string_literal: true

# app/jobs/users/link_contacts_job.rb
# Backfills Contact.linked_user_id across existing workspaces once a user
# confirms their email address, without exposing or sharing private atoms.
module Users
  class LinkContactsJob < ApplicationJob
    queue_as :default

    def perform(user_id)
      user = User.kept.find_by(id: user_id)
      return if user.nil?

      Contacts::SyncService.link_user!(user)
    end
  end
end
