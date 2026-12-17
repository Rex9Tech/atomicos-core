# frozen_string_literal: true

module ContactConstants
  MAX_CONTACTS_PER_MEETING = 50
  MAX_DISPLAY_NAME_LENGTH = 120

  module Source
    CALENDAR = "calendar"
    TRANSCRIPT = "transcript"
    MENTION = "mention"
    MANUAL = "manual"

    ALL = [ CALENDAR, TRANSCRIPT, MENTION, MANUAL ].freeze
  end

  module RsvpStatus
    ACCEPTED = "accepted"
    TENTATIVE = "tentative"
    DECLINED = "declined"
    NEEDS_ACTION = "needs_action"

    ALL = [ ACCEPTED, TENTATIVE, DECLINED, NEEDS_ACTION ].freeze
  end
end
