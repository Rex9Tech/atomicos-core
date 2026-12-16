# frozen_string_literal: true

# app/constants/atom_constants.rb
module AtomConstants
  module Source
    NOTE    = "note".freeze
    URL     = "url".freeze
    ASSET   = "asset".freeze
    SHARE   = "share".freeze
    MEETING = "meeting".freeze

    ALL = [ NOTE, URL, ASSET, SHARE, MEETING ].freeze
  end

  module Status
    DRAFT      = "draft".freeze
    PROCESSING = "processing".freeze
    COMPLETED  = "completed".freeze
    FAILED     = "failed".freeze

    ALL = [ DRAFT, PROCESSING, COMPLETED, FAILED ].freeze
  end

  module RecordingStatus
    IDLE       = "idle".freeze
    RECORDING  = "recording".freeze
    PAUSED     = "paused".freeze
    PROCESSING = "processing".freeze
    COMPLETED  = "completed".freeze

    ALL = [ IDLE, RECORDING, PAUSED, PROCESSING, COMPLETED ].freeze
  end

  module FailureReason
    INSUFFICIENT_CREDITS = "insufficient_credits".freeze

    ALL = [ INSUFFICIENT_CREDITS ].freeze
  end

  module ReminderStatus
    PROPOSED  = "proposed".freeze
    CONFIRMED = "confirmed".freeze
    DISMISSED = "dismissed".freeze

    ALL = [ PROPOSED, CONFIRMED, DISMISSED ].freeze
  end

  module MetadataKey
    REMINDERS   = "reminders".freeze
    SMART_NOTES = "smart_notes".freeze
  end

  module SummaryBlockKey
    TYPE = "type".freeze
    TEXT = "text".freeze
  end

  module SummaryBlockType
    SUMMARY = "summary".freeze
  end

  module ReminderKey
    ID          = "id".freeze
    TITLE       = "title".freeze
    KIND        = "kind".freeze
    STATUS      = "status".freeze
    DATE        = "date".freeze
    TIME        = "time".freeze
    WINDOW      = "window".freeze
    TIMEZONE    = "timezone".freeze
    DUE_AT      = "due_at".freeze
    REMIND_AT   = "remind_at".freeze
    COMPLETED   = "completed".freeze
    NOTIFIED_AT = "notified_at".freeze

    ALL = [ ID, TITLE, KIND, STATUS, DATE, TIME, WINDOW, TIMEZONE, DUE_AT, REMIND_AT, COMPLETED, NOTIFIED_AT ].freeze
  end

  module ReminderWindow
    EXACT     = "exact".freeze
    MORNING   = "morning".freeze
    AFTERNOON = "afternoon".freeze
    EVENING   = "evening".freeze
    NIGHT     = "night".freeze

    ALL = [ EXACT, MORNING, AFTERNOON, EVENING, NIGHT ].freeze
  end

  module ReminderKind
    MEETING = "meeting".freeze
    TASK    = "task".freeze

    ALL = [ MEETING, TASK ].freeze
  end

  module Share
    PATH_PREFIX = "/shared".freeze

    def self.path_for(token)
      "#{PATH_PREFIX}/#{token}"
    end
  end
end
