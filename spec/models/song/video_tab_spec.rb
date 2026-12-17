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

  it "imports the score, audio, and sync points, named by the score, replacing its earlier import" do
    messages = []
    song = Song.import_video_tab!(directory) { messages << it }

    expect(song.reload).to have_attributes(source: 'video_tab', title: "Practice Etude", artist: "Tabby", tempo: 96,
                                           track_types: %w[bass])
    expect(song.sync_points).to eq sync_points
    expect(song.score.original_filename).to eq 'score.gp'
    expect(song.audio.original_filename).to eq 'audio.mp3'
    expect(messages).to eq ["Creating Tabby - Practice Etude", "Searching for cover art", "Warning: No cover art found"]

    directory.join('sync_points.json').write(JSON.generate(sync_points.first(1)))
    expect(Song.import_video_tab!(directory)).to eq song
    expect(song.reload.sync_points).to eq sync_points.first(1)
  end

  it "imports a Guitar Pro 8 file with its backing track and sync points, replacing the song's earlier import" do
    path = directory.join('Etude.gp')
    FileUtils.cp(file_fixture('Practice Etude (backing track).gp'), path)
    earlier = Song.import_video_tab!(directory)

    song = Song.import_video_tab!(path)
    expect(song).to eq earlier
    expect(song.reload).to have_attributes(source: 'video_tab', title: "Practice Etude", artist: "Tabby", tempo: 96)
    expect(song.sync_points.pluck('millisecondOffset')).to eq [500, 16500]
    expect(song.score.original_filename).to eq 'Etude.gp'
    expect(song.audio.original_filename).to eq "Tabby - Practice Etude.mp3"
    expect(song.audio.read).to eq file_fixture('empty.mp3').binread
  end

  it "raises Song::VideoTab::Error for a Guitar Pro file without a backing track" do
    path = directory.join('score.gp')
    expect { Song.import_video_tab!(path) }.to raise_error(Song::VideoTab::Error, "#{path} has no backing track")
    expect(Song.count).to eq 0
  end

  it "lists the songs in a directory of Guitar Pro files" do
    files = %w[B.gp A.gp].map { directory.join('songs', it) }
    directory.join('songs').mkpath
    FileUtils.touch(files)

    expect(Song.video_tab_paths(directory.join('songs'))).to eq files.reverse
    expect(Song.video_tab_paths(directory)).to eq [directory]
    expect(Song.video_tab_paths(files.first)).to eq [files.first]
  end

  it "raises Song::VideoTab::Error for missing files or an unreadable score" do
    directory.join('sync_points.json').delete
    directory.join('audio.json').delete
    expect { Song.import_video_tab!(directory) }
      .to raise_error(Song::VideoTab::Error, "#{directory} has no audio.json and sync_points.json")

    directory.join('audio.json').write(JSON.generate(file: 'audio.mp3'))
    directory.join('sync_points.json').write('[]')
    directory.join('score.gp').write('not a score')
    allow(Rails.logger).to receive(:error) # Nodo logs the JavaScript error
    expect { Song.import_video_tab!(directory) }.to raise_error(Song::VideoTab::Error, /Can't read .*score\.gp/)
    expect(Song.count).to eq 0
  end
end
