# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Song::Import do
  let(:score) { file_fixture('Practice Etude.gp') }
  let(:audio) { file_fixture('empty.mp3') }
  let(:sync_points) { [{ 'barIndex' => 0, 'barOccurence' => 0, 'barPosition' => 0, 'millisecondOffset' => 250 }] }

  before { allow(CoverArt).to receive(:search).and_return(nil) }

  def import(source: :video_tab, title: "Practice Etude", artist: "Tabby", **, &)
    Song.import(source:, title:, artist:, score:, audio:, sync_points:, **, &)
  end

  it "creates a song, then replaces the one with the same source, title, and artist" do
    messages = []
    song = import(tempo: 96) { messages << it }

    expect(song).to be_persisted
    expect(song).to have_attributes(source: 'video_tab', title: "Practice Etude", artist: "Tabby", tempo: 96,
                                    sync_points:, track_types: %w[bass])
    expect(song.score.original_filename).to eq 'Practice Etude.gp'
    expect(song.audio.original_filename).to eq 'empty.mp3'
    expect(messages).to eq ["Creating Tabby - Practice Etude", "Searching for cover art", "Warning: No cover art found"]

    messages.clear
    expect(import(tempo: 120) { messages << it }).to eq song
    expect(song.reload.tempo).to eq 120
    expect(messages.first).to eq "Replacing Tabby - Practice Etude"

    expect(import(artist: "", title: "Etude")).to eq import(artist: nil, title: "Etude")
    expect(Song.count).to eq 2
  end

  it "replaces the given song" do
    song = create(:song, title: "Old Title", source: :songsterr)
    expect(import(source: :songsterr, song:)).to eq song
    expect(song.reload.title).to eq "Practice Etude"
  end

  it "keeps a song from another source, copying its cover, with the new song just before it in its playlists" do
    songsterr = create(:song, source: :songsterr, cover: file_fixture('cover.jpg').open)
    other = create(:song, title: "Other")
    playlist = create(:playlist, user: create(:user), songs: [other, songsterr])
    messages = []

    song = import { messages << it }

    expect(song).not_to eq songsterr
    expect(songsterr.reload.title).to eq "Practice Etude"
    expect(song.cover).to be_present
    expect(playlist.reload.ordered_songs).to eq [other, song, songsterr]
    expect(messages).to eq ["Creating Tabby - Practice Etude", "Copied the cover art of the Songsterr version"]

    import
    expect(playlist.reload.ordered_songs).to eq [other, song, songsterr] # replacing the song keeps its place
  end

  it "imports a song without a score yet as a new song" do
    other = create(:song, source: :video_tab, cover: file_fixture('cover.jpg').open)
    playlist = create(:playlist, user: create(:user), songs: [other])
    song = SongsterrImportJob.start(Song.new(source: :songsterr, title: "Practice Etude", artist: "Tabby")).song
    messages = []

    expect(import(source: :songsterr, song:) { messages << it }).to eq song
    expect(song.reload.score).to be_present
    expect(playlist.reload.ordered_songs).to eq [song, other]
    expect(messages).to eq ["Creating Tabby - Practice Etude", "Copied the cover art of the Video tab version"]
  end

  it "attaches cover art when found, and imports without it when the catalogs fail" do
    match = CoverArt::Match.new(source: :deezer, artist: "Tabby", title: "Practice Etude", album: "Etudes",
                                image_url: 'https://cdn.example/etudes.jpg')
    allow(CoverArt).to receive(:search).with(artist: "Tabby", title: "Practice Etude").and_return(match)
    stub_request(:get, match.image_url).to_return(body: file_fixture('cover.jpg').binread)
    messages = []

    expect(import { messages << it }.cover).to be_present
    expect(messages).to include "Found cover art for Etudes on deezer"

    Song.destroy_all
    allow(CoverArt).to receive(:search).and_raise(CoverArt::Error, "Failed to fetch")
    messages.clear
    expect(import { messages << it }).to be_persisted
    expect(messages).to include "Warning: Can't fetch cover art: Failed to fetch"
  end

  it "raises ActiveRecord::RecordInvalid, leaving the database untouched, for an invalid song" do
    songsterr = create(:song, source: :songsterr)
    playlist = create(:playlist, user: create(:user), songs: [songsterr])

    expect { import(title: "") }.to raise_error(ActiveRecord::RecordInvalid, /Title can't be blank/)
    expect(Song.count).to eq 1
    expect(playlist.reload.song_ids).to eq [songsterr.id]
  end
end
