class AddGoogleCalendarDomainPermissions < ActiveRecord::Migration[8.1]
  RESOURCE = "google_calendar".freeze

  def up
    # The new Google Calendar integration resource, so the IAM authorization
    # concern stops 403-ing regular users on their own connection + events
    # endpoints.
    Iam::Permission::ACTIONS.each do |action|
      Iam::Permission.find_or_create_by!(action: action, resource: RESOURCE)
    end

    super_admin = Iam::Role.find_by(name: IamConstants::Role::SUPER_ADMIN)
    admin = Iam::Role.find_by(name: IamConstants::Role::ADMIN)
    default_user = Iam::Role.find_by(name: IamConstants::Role::USER)

    # Super admin: every permission (covers the new ones).
    if super_admin
      Iam::Permission.find_each do |perm|
        Iam::RolePermission.find_or_create_by!(role: super_admin, permission: perm)
      end
    end

    # Admin: everything except restricted resources.
    if admin
      Iam::Permission.where.not(resource: IamConstants::Role::RESTRICTED_FOR_ADMIN).find_each do |perm|
        Iam::RolePermission.find_or_create_by!(role: admin, permission: perm)
      end
    end

    # Default user role: the full Google Calendar resource (every user
    # manages their own connection).
    if default_user
      Iam::Permission.where(resource: RESOURCE).find_each do |perm|
        Iam::RolePermission.find_or_create_by!(role: default_user, permission: perm)
      end
    end
  end

  def down
    Iam::Permission.where(resource: RESOURCE).destroy_all
  end
end
