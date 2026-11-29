# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Song::VideoTab do
  let(:directory) { Pathname(Dir.mktmpdir('video-tab')) }
  let(:sync_points) do
    [{ 'barIndex' => 0, 'barOccurence' => 0, 'barPosition' => 0.5, 'millisecondOffset' => 0 },
     { 'barIndex' => 1, 'barOccurence' => 0, 'barPosition' => 0, 'millisecondOffset' => 1250 }]
  end

  before do
    FileUtils.cp(file_fixture('Practice Etude.gp'), directory.join('score.gp'))
    FileUtils.cp(file_fixture('empty.mp3'), directory.join('audio.mp3'))
    directory.join('audio.json').write(JSON.generate(file: 'audio.mp3', codec: 'mp3', start: 0))
    directory.join('sync_points.json').write(JSON.generate(sync_points))
    allow(CoverArt).to receive(:search).and_return(nil)
  end

  after { directory.rmtree }

  it "imports the score, audio, and sync points, named by the score" do
    messages = []
    song = Song.import_video_tab!(directory) { messages << it }

    expect(song.reload).to have_attributes(title: "Practice Etude", artist: "Tabby", tempo: 96, track_types: %w[bass])
    expect(song.sync_points).to eq sync_points
    expect(song.score.original_filename).to eq 'score.gp'
    expect(song.audio.original_filename).to eq 'audio.mp3'
    expect(messages).to eq ["Creating Tabby - Practice Etude", "No cover art found"]
  end

  it "replaces the song with the same title and artist" do
    song = create(:song, :with_audio)
    directory.join('sync_points.json').write(JSON.generate(sync_points.first(1)))
    messages = []

    expect { Song.import_video_tab!(directory) { messages << it } }.not_to change(Song, :count)
    expect(song.reload.sync_points).to eq sync_points.first(1)
    expect(song.audio.original_filename).to eq 'audio.mp3'
    expect(messages.first).to eq "Replacing Tabby - Practice Etude"
  end

  it "keeps a Songsterr import, renamed, with the new song before it in its playlists" do
    songsterr = create(:song, cover: file_fixture('cover.jpg').open)
    create(:songsterr_song, song: songsterr)
    other = create(:song, title: "Other")
    playlist = create(:playlist, user: create(:user), songs: [other, songsterr])
    messages = []

    song = Song.import_video_tab!(directory) { messages << it }

    expect(song).not_to eq songsterr
    expect(songsterr.reload.title).to eq "Practice Etude [Songsterr]"
    expect(song).to have_attributes(title: "Practice Etude", artist: "Tabby")
    expect(song.cover).to be_present
    expect(playlist.reload.ordered_songs).to eq [other, song, songsterr]
    expect(messages).to eq ["Renaming the Songsterr import to Practice Etude [Songsterr]", "Creating Tabby - Practice Etude",
                            "Copied the Songsterr import's cover art"]

    expect { Song.import_video_tab!(directory) }.not_to change(Song, :count) # replacing its own import next time
  end

  it "attaches cover art when found, and imports without it when the catalogs fail" do
    match = CoverArt::Match.new(source: :deezer, artist: "Tabby", title: "Practice Etude", album: "Etudes",
                                image_url: 'https://cdn.example/etudes.jpg')
    allow(CoverArt).to receive(:search).with(artist: "Tabby", title: "Practice Etude").and_return(match)
    stub_request(:get, match.image_url).to_return(body: file_fixture('cover.jpg').binread)
    messages = []

    expect(Song.import_video_tab!(directory) { messages << it }.cover).to be_present
    expect(messages).to include "Found cover art for Etudes on deezer"

    Song.destroy_all
    allow(CoverArt).to receive(:search).and_raise(CoverArt::Error, "Failed to fetch")
    messages.clear
    expect(Song.import_video_tab!(directory) { messages << it }).to be_persisted
    expect(messages).to include "Can't fetch cover art: Failed to fetch"
  end

  it "raises Song::VideoTab::Error for missing files or an unreadable score, leaving the database untouched" do
    songsterr = create(:song)
    create(:songsterr_song, song: songsterr)
    directory.join('sync_points.json').delete
    directory.join('audio.json').delete
    expect { Song.import_video_tab!(directory) }
      .to raise_error(Song::VideoTab::Error, "#{directory} has no audio.json and sync_points.json")

    directory.join('audio.json').write(JSON.generate(file: 'audio.mp3'))
    directory.join('sync_points.json').write('[]')
    directory.join('score.gp').write('not a score')
    allow(Rails.logger).to receive(:error) # Nodo logs the JavaScript error
    expect { Song.import_video_tab!(directory) }.to raise_error(Song::VideoTab::Error, /Can't read .*score\.gp/)
    expect(songsterr.reload.title).to eq "Practice Etude"
  end
end
