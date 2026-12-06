# frozen_string_literal: true

require 'rails_helper'
require 'active_job/continuation/test_helper'

RSpec.describe SongProcessingJob do
  include ActiveJob::Continuation::TestHelper

  let(:job_class) do
    stub_const('AutoSyncTestJob', Class.new(described_class) do
      self.tool = :auto_sync

      cattr_accessor :failure

      def perform(_analysis)
        step(:listen) { log("Listening") }
        step :match
      end

    private

      def match
        raise failure if failure

        analysis.update!(details: { 'bars' => analysis.settings['bars'] })
        log("Matched")
      end
    end)
  end
  let(:song) { create(:song) }

  it "runs the tool on the song, logging its progress, unless it's already in progress" do
    analysis = job_class.start(song, bars: 4)
    expect(analysis.reload).to have_attributes(tool: 'auto_sync', status: 'queued', settings: { 'bars' => 4 })
    expect(job_class.start(song, bars: 8)).to eq analysis
    expect(job_class).to have_been_enqueued.once.with(analysis)

    perform_enqueued_jobs
    expect(analysis.reload).to have_attributes(status: 'succeeded', step: nil, details: { 'bars' => 4 }, error: nil)
    expect(analysis.log.pluck('message')).to eq %w[Listening Matched]
    expect(song.analyses).to eq [analysis]

    job_class.start(song, bars: 8)
    expect(analysis.reload).to have_attributes(status: 'queued', settings: { 'bars' => 8 }, details: {}, log: [])
  end

  it "resumes an interrupted job from its current step, queued meanwhile" do
    analysis = job_class.start(song)

    interrupt_job_after_step(job_class, :listen) { perform_enqueued_jobs }
    expect(analysis.reload).to have_attributes(status: 'queued', step: 'listen')
    expect(job_class).to have_been_enqueued.with(analysis)

    perform_enqueued_jobs
    expect(analysis.reload).to have_attributes(status: 'succeeded', step: nil)
    expect(analysis.log.pluck('message')).to eq %w[Listening Matched] # listen isn't run again
  end

  it "fails the analysis with the error of a failed job" do
    job_class.failure = RuntimeError.new("no beats found")
    analysis = job_class.start(song)

    expect { perform_enqueued_jobs }.to raise_error RuntimeError
    expect(analysis.reload).to have_attributes(status: 'failed', step: 'match', error: "no beats found")
  end

  it "discards the job of a deleted song" do
    job_class.start(song)
    song.destroy!
    expect { perform_enqueued_jobs }.not_to raise_error
    expect(SongAnalysis.count).to eq 0
  end

  it "keeps only the latest log messages" do
    analysis = create(:song).analyses.create!(tool: :transcription, log: Array.new(SongAnalysis::LOG_LIMIT) { { 'message' => it } })
    analysis.log!("Done")
    expect(analysis.reload.log.size).to eq SongAnalysis::LOG_LIMIT
    expect(analysis.log.values_at(0, -1).pluck('message')).to eq [1, "Done"]
  end
end
