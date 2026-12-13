# frozen_string_literal: true

require 'rails_helper'
require 'songsterr'

RSpec.describe Songsterr::Page do
  let(:metadata) { songsterr_export_data['current'] }

  def page_with_videos(videos)
    described_class.new(metadata.merge('videos' => videos.map(&:stringify_keys)))
  end

  it "extracts song metadata" do
    page = described_class.new(metadata)
    expect(page).to have_attributes(
      song_id: 1001, revision_id: 2002, image: 'v4-1-1-PracticeEtude', title: "Practice Etude", artist: "Tabby",
      tags: %w[etude exercise practice], recording_video_ids: %w[EtudeOrigin EtudeAltern],
      url: 'https://www.songsterr.com/a/wsa/tabby-practice-etude-tab-s1001',
    )
    expect(page.tracks.pluck('partId', 'title')).to eq [[0, "Distortion Guitar"], [1, "Electric Bass (finger)"], [2, "Drums"]]
  end

  it "ignores original videos that aren't done processing" do
    page = page_with_videos([{ videoId: 'pending', status: 'processing', feature: nil },
                             { videoId: 'backing', status: 'done', feature: 'backing' }])
    expect(page.recording_videos).to be_empty
  end

  it "lists recording videos: the original, then alternatives, skipping backing, solo, unprocessed, and duplicate videos" do
    page = page_with_videos([
      { id: 1, videoId: 'alt1', status: 'done', feature: 'alternative' },
      { id: 2, videoId: 'backing', status: 'done', feature: 'backing' },
      { id: 3, videoId: 'original', status: 'done', feature: nil },
      { id: 4, videoId: 'solo', status: 'done', feature: 'solo' },
      { id: 5, videoId: 'pending', status: 'processing', feature: 'alternative' },
      { id: 6, videoId: 'alt2', status: 'done', feature: 'alternative' },
      { id: 1, videoId: 'alt1', status: 'done', feature: 'alternative' },
      { id: 7, videoId: 'original', status: 'done', feature: 'alternative' }
    ])
    expect(page.recording_videos.pluck('id', 'videoId')).to eq [[3, 'original'], [1, 'alt1'], [6, 'alt2'], [7, 'original']]
    expect(page.recording_video_ids).to eq %w[original alt1 alt2]
  end

  it "raises on invalid song data" do
    [nil, [], {}, metadata.merge('songId' => '1001'), metadata.merge('revisionId' => 0), metadata.except('image'),
     metadata.merge('title' => nil), metadata.merge('tracks' => {}), metadata.merge('videos' => ['x'])].each do |invalid|
      expect { described_class.new(invalid) }.to raise_error(Songsterr::Error, /Invalid Songsterr song data/), invalid.inspect
    end
  end
end
