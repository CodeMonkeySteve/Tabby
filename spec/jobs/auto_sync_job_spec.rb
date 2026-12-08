# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AutoSyncJob do
  include ActiveJob::TestHelper

  let(:previous_sync_points) { [{ 'barIndex' => 0, 'barOccurence' => 0, 'barPosition' => 0, 'millisecondOffset' => 0 }] }
  let(:song) { create(:song, :with_audio, sync_points: previous_sync_points) }
  let!(:analysis) { described_class.start(song) }
  let(:sync_points) do
    [{ 'barIndex' => 0, 'barOccurence' => 0, 'barPosition' => 0, 'millisecondOffset' => 250 },
     { 'barIndex' => 1, 'barOccurence' => 0, 'barPosition' => 0, 'millisecondOffset' => 2250 }]
  end
  let(:problems) do
    [{ 'kind' => 'match', 'bars' => '3-4', 'message' => "The score's notes don't line up with the recording" },
     { 'kind' => 'tempo', 'bars' => '9', 'message' => "Played at 1.30x the score's tempo" }]
  end

  it "replaces the song's sync points with ones found from its score and audio, logging the doubtful bars" do
    allow(MediaTools).to receive(:auto_sync) do |audio_path, notes_path, &log|
      expect(File.binread(audio_path)).to eq file_fixture('empty.mp3').binread
      notes = JSON.parse(File.read(notes_path))
      expect(notes['bars'].first).to include('barIndex' => 0, 'occurrence' => 0, 'ms' => 0)
      expect(notes['notes'].first).to include('pitch', 'start', 'duration', 'percussion' => false)
      log.("Aligning #{notes['bars'].size} bars to the recording")
      { 'syncPoints' => sync_points, 'problems' => problems, 'tuning' => -12, 'chromaShift' => 0 }
    end
    perform_enqueued_jobs

    expect(analysis.reload).to have_attributes(status: 'succeeded', error: nil)
    expect(analysis.details).to eq('problems' => problems, 'tuning' => -12, 'chromaShift' => 0,
                                   'previousSyncPoints' => previous_sync_points)
    expect(analysis.log.pluck('message')).to match [/\AAligning \d+ bars to the recording\z/,
                                                    "Bars 3-4: The score's notes don't line up with the recording",
                                                    "Bar 9: Played at 1.30x the score's tempo"]
    expect(song.reload.sync_points).to eq sync_points
  end

  it "fails the sync when the tool fails, keeping the song's sync points" do
    allow(MediaTools).to receive(:auto_sync).and_raise(MediaTools::Error, "tabby-sync failed (exit 1):\nValueError")
    perform_enqueued_jobs
    expect(analysis.reload).to have_attributes(status: 'failed', error: "tabby-sync failed (exit 1):\nValueError")
    expect(song.reload.sync_points).to eq previous_sync_points
  end
end
