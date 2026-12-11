# frozen_string_literal: true

# app/services/message_service/contact.rb
module MessageService
  class Contact < Base
    CONTACTS_FETCHED = "contact.contacts_fetched"
    CONTACT_FETCHED = "contact.contact_fetched"
    CONTACT_CREATED = "contact.contact_created"
    CONTACT_UPDATED = "contact.contact_updated"
    CONTACT_DELETED = "contact.contact_deleted"
    CONTACT_NOT_FOUND = "contact.contact_not_found"
    CREATE_FAILED = "contact.create_failed"
    UPDATE_FAILED = "contact.update_failed"

    ATOM_CONTACTS_FETCHED = "contact.atom_contacts_fetched"
    ATOM_CONTACT_FETCHED = "contact.atom_contact_fetched"
    ATOM_CONTACT_CREATED = "contact.atom_contact_created"
    ATOM_CONTACT_UPDATED = "contact.atom_contact_updated"
    ATOM_CONTACT_DELETED = "contact.atom_contact_deleted"
    ATOM_CONTACT_NOT_FOUND = "contact.atom_contact_not_found"
  end
end
