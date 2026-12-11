# frozen_string_literal: true

# A background tool's processing of a song: its status, progress, and results (see SongProcessingJob)
class SongAnalysis < ApplicationRecord
  LOG_LIMIT = 200

  belongs_to :song

  torque_enum :tool
  torque_enum :status

  broadcasts_refreshes_to :song

  def in_progress? = queued? || running?

  # The SongProcessingJob subclass that runs the tool, e.g. SongsterrImportJob
  def job_class = "#{tool.to_s.camelize}Job".constantize

  # Runs the tool again with the same settings, but for the changes
  def retry!(**changes) = job_class.start(song, **settings.symbolize_keys, **changes)

  # Clears the last run's progress and results, for a new run with the settings
  def restart!(settings = {})
    update!(status: :queued, step: nil, settings:, details: {}, log: [], error: nil)
  end

  # Appends a progress message, dropping the oldest beyond LOG_LIMIT
  def log!(message)
    update!(log: [*log, { 'at' => Time.current.iso8601(3), 'message' => message }].last(LOG_LIMIT))
  end
end
