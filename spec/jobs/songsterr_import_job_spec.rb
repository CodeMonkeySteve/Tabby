# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SongsterrImportJob do
  include ActiveJob::TestHelper

  let(:export) { songsterr_export }
  let!(:analysis) { described_class.import(Song.new(source: :songsterr, title: "Practice Etude", artist: "Tabby"), export) }
  let(:song) { analysis.song }

  def import(&)
    allow(Song).to receive(:from_songsterr).with(having_attributes(page: having_attributes(song_id: 1001)), song:, &)
  end

  it "imports the export into its song, logging the import's progress" do
    import do |imported, song:, &log|
      expect(imported).to have_attributes(parts: export.parts, video_points: export.video_points)
      log.("Converting score")
      song.update!(score: upload_fixture('Practice Etude.gp', 'audio/x-gtp'))
    end
    perform_enqueued_jobs

    expect(analysis.reload).to have_attributes(status: 'succeeded', error: nil)
    expect(analysis.settings['export']).to include('storage' => 'cache')
    expect(analysis.log.pluck('message')).to eq ["Converting score"]
    expect(song.reload.score).to be_present
  end

  it "fails the import, keeping its log, when the song can't be imported or saved" do
    import do |_export, **, &log|
      log.("Converting score")
      raise Songsterr::Error, "No usable recording video"
    end
    expect { perform_enqueued_jobs }.not_to raise_error
    expect(analysis.reload).to have_attributes(status: 'failed', error: "No usable recording video")
    expect(analysis.log.pluck('message')).to eq ["Converting score"]
    expect(song.reload.score).to be_nil

    analysis.retry!
    import { raise ActiveRecord::RecordInvalid, Song.new(title: "").tap(&:validate) }
    perform_enqueued_jobs
    expect(analysis.reload.error).to include "Title can't be blank"
  end

  it "fails the import when its export has been cleaned from the upload cache" do
    ApplicationUploader.uploaded_file(analysis.settings['export']).delete
    perform_enqueued_jobs
    expect(analysis.reload).to have_attributes(status: 'failed', error: /expired, so send the song to Tabby again/)
  end

  it "fails the import and raises unexpected errors" do
    import { raise "boom" }
    expect { perform_enqueued_jobs }.to raise_error RuntimeError, "boom"
    expect(analysis.reload).to have_attributes(status: 'failed', error: "boom")
  end
end
