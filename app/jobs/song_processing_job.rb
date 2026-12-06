# frozen_string_literal: true

# The base of the jobs that run a tool on a song, tracking each run in the song's SongAnalysis for the tool: its status, its
# current step (resumable after an interruption, see ActiveJob::Continuable), and its log.  Subclasses set the tool, and define
# #perform with steps.  Only one runs at a time for a song, since later tools may use earlier ones' results.
class SongProcessingJob < ApplicationJob
  # before the status tracking, so it resumes interrupted jobs outside of it
  include ActiveJob::Continuable

  # only interruptions resume a job, since an error would likely recur; subclasses retry_on transient ones
  self.resume_errors_after_advancing = false

  # Time for the page that started the job to subscribe to the song's page refreshes, which are otherwise missed
  START_DELAY = 2.seconds

  class_attribute :tool

  limits_concurrency key: ->(analysis) { analysis.song }, group: 'song_processing', duration: 2.hours

  around_perform :track_status

  # a deleted song's analysis has gone with it
  discard_on ActiveJob::DeserializationError

  after_discard do |_job, error|
    analysis.update!(status: :failed, error: error.message) unless error.is_a?(ActiveJob::DeserializationError)
  end

  # Starts the tool on the song (saving it, if it's new) with the settings, returning its SongAnalysis, unless it's already in
  # progress.  Raises ActiveRecord::RecordInvalid if the song can't be saved.
  def self.start(song, **settings)
    analysis = song.analyses.find_or_initialize_by(tool:)
    return analysis if analysis.persisted? && analysis.in_progress?

    analysis.restart!(settings)
    set(wait: START_DELAY).perform_later(analysis)
    analysis
  end

  def analysis = arguments.first

  # Records the step as the analysis's current one when it runs (rather than being skipped, as completed before an interruption)
  def step(name, start: nil, isolated: false, &block)
    block ||= method(name).then { |step_method| ->(step) { step_method.arity.zero? ? step_method.call : step_method.call(step) } }
    super do |step|
      analysis.update!(step: name)
      block.call(step)
    end
  end

private

  def log(message)
    logger.info("#{self.class.name} #{analysis.song_id}: #{message}")
    analysis.log!(message)
  end

  # An exception leaves the analysis queued, for its resumption or retry, unless it's discarded (failing the analysis)
  def track_status
    analysis.running!
    yield
    analysis.update!(status: :succeeded, step: nil)
  ensure
    analysis.queued! if analysis.running?
  end
end
