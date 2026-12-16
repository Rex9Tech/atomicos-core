module MessageService
  class Recording < Base
    TITLE_REQUIRED = "recording.title_required"
    TITLE_PARAMETER_MISSING = "recording.title_parameter_missing"
    RECORDING_CREATED = "recording.created"
    RECORDING_UPDATED = "recording.updated"
    RECORDING_FINISHED = "recording.finished"
    RECORDING_FETCHED = "recording.fetched"
    RECORDING_NOT_FOUND = "recording.not_found"
    UPDATE_FAILED = "recording.update_failed"
    REPROCESS_STARTED = "recording.reprocess_started"
    REPROCESS_NOT_AVAILABLE = "recording.reprocess_not_available"
    UPLOAD_FAILURE_RECORDED = "recording.upload_failure_recorded"
    SEGMENT_RECORDED = "recording.segment_recorded"
    SEGMENT_INVALID = "recording.segment_invalid"
  end
end
