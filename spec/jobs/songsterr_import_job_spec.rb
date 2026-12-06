# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SongsterrImportJob do
  include ActiveJob::TestHelper

  let(:match) do
    Song::SongsterrMatch.new(song_id: 1001, artist: "Tabby", title: "Practice Etude", track_types: %w[vocals bass])
  end
  let!(:analysis) { described_class.start(Song.new(source: :songsterr, title: match.title, artist: match.artist), **match.to_h) }
  let(:song) { analysis.song }

  def import(&)
    allow(Song).to receive(:from_songsterr).with(match.url, song:, &)
  end

  it "imports the match into its song, logging the import's progress" do
    import do |_url, song:, &log|
      log.("Downloading 3 tracks")
      song.update!(score: upload_fixture('Practice Etude.gp', 'audio/x-gtp'))
    end
    perform_enqueued_jobs

    expect(analysis.reload).to have_attributes(status: 'succeeded', error: nil)
    expect(analysis.log.pluck('message')).to eq ["Downloading 3 tracks"]
    expect(song.reload.score).to be_present
  end

  it "fails the import, keeping its log, when the song can't be imported or saved" do
    import do |_url, **, &log|
      log.("Downloading 3 tracks")
      raise Songsterr::Error, "No usable recording video"
    end
    expect { perform_enqueued_jobs }.not_to raise_error
    expect(analysis.reload).to have_attributes(status: 'failed', error: "No usable recording video")
    expect(analysis.log.pluck('message')).to eq ["Downloading 3 tracks"]
    expect(song.reload.score).to be_nil

    analysis.retry!
    import { raise ActiveRecord::RecordInvalid, Song.new(title: "").tap(&:validate) }
    perform_enqueued_jobs
    expect(analysis.reload.error).to include "Title can't be blank"
  end

  it "fails the import and raises unexpected errors" do
    import { raise "boom" }
    expect { perform_enqueued_jobs }.to raise_error RuntimeError, "boom"
    expect(analysis.reload).to have_attributes(status: 'failed', error: "boom")
  end
end
