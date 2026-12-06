# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SongsterrImportJob do
  include Turbo::Streams::StreamName # for stream_name_from

  before { ActionCable.server.pubsub.clear }

  # The <turbo-stream> elements broadcast to a stream by the block (turbo-rails' own capture helper needs Minitest)
  def capture_turbo_stream_broadcasts(streamables)
    name = stream_name_from(streamables)
    yield
    ActionCable.server.pubsub.broadcasts(name).map { Nokogiri::HTML5.fragment(JSON.parse(it)).at_css('turbo-stream') }
  end

  let(:user) { create(:user, instrument_types: %w[bass]) }
  let(:match) do
    Song::SongsterrMatch.new(song_id: 1001, artist: "Tabby", title: "Practice Etude", track_types: %w[vocals bass])
  end
  let(:stream) { described_class.stream(user, match) }

  def perform = described_class.perform_now(user, match.to_h)

  it "broadcasts the import's progress and then the song's card" do
    create(:playlist, name: "Gig", user:)
    allow(Song).to receive(:from_songsterr).with(match.url) do |_url, &log|
      log.("Downloading 3 tracks")
      create(:song, source: :songsterr, songsterr_song: build(:songsterr_song, id: 1001, song: nil))
    end

    broadcasts = capture_turbo_stream_broadcasts(stream) { perform }
    song = SongsterrSong.find(1001).song
    player_path = Rails.application.routes.url_helpers.player_path(song)

    expect(broadcasts.map { [it['action'], it['target']] }).to eq [%w[append songsterr_1001_log], %w[replace songsterr_1001]]
    expect(broadcasts.first.at_css('template li').text).to eq "Downloading 3 tracks"
    expect(broadcasts.last.at_css("a[href='#{player_path}']").text).to include "Play"
    expect(broadcasts.last.css('.dropdown-menu .form-check-label').map(&:text)).to eq ["Gig"]
    expect(broadcasts.last.at_css('a[target=_blank]')['href']).to end_with '-tab-s1001t1' # the user's bass track
  end

  it "keeps the import log on the song's card when it has warnings, highlighting them" do
    warning = "Warning: unmapped Songsterr data beat.fadeIn (1×)"
    allow(Song).to receive(:from_songsterr).with(match.url) do |_url, &log|
      log.("Downloading 3 tracks")
      log.(warning)
      create(:song, source: :songsterr, songsterr_song: build(:songsterr_song, id: 1001, song: nil))
    end

    card = capture_turbo_stream_broadcasts(stream) { perform }.last

    expect(card.css('.songsterr-log li').map(&:text)).to eq ["Downloading 3 tracks", warning]
    expect(card.css('.songsterr-log li.text-warning-emphasis').map(&:text)).to eq [warning]
  end

  it "drops the import log from the song's card when it has no warnings" do
    allow(Song).to receive(:from_songsterr).with(match.url) do |_url, &log|
      log.("Downloading 3 tracks")
      create(:song, source: :songsterr, songsterr_song: build(:songsterr_song, id: 1001, song: nil))
    end

    expect(capture_turbo_stream_broadcasts(stream) { perform }.last.at_css('.songsterr-log')).to be_nil
  end

  it "broadcasts the failure, with a retry, when the import fails" do
    allow(Song).to receive(:from_songsterr).and_raise(Songsterr::Error, "No usable recording video")

    broadcasts = capture_turbo_stream_broadcasts(stream) { perform }

    expect(broadcasts.last['action']).to eq 'replace'
    expect(broadcasts.last.at_css('.alert-danger').text).to include "No usable recording video"
    expect(broadcasts.last.at_css('form button').text).to include "Retry Import"
    expect(Song.count).to eq 0
  end

  it "broadcasts and logs the failure of an invalid song" do
    allow(Song).to receive(:from_songsterr).and_raise(ActiveRecord::RecordInvalid, Song.new(title: "").tap(&:validate))
    allow(Rails.logger).to receive(:error)
    broadcasts = capture_turbo_stream_broadcasts(stream) { perform }
    expect(broadcasts.last.at_css('.alert-danger').text).to include "Title can't be blank"
    expect(Rails.logger).to have_received(:error).with(/\ASongsterr import #{match.url} failed to save: .*Title can't be blank/)
  end

  it "broadcasts unexpected errors before raising them, so the card doesn't spin forever" do
    allow(Song).to receive(:from_songsterr).and_raise(RuntimeError, "boom")
    broadcasts = capture_turbo_stream_broadcasts(stream) do
      expect { perform }.to raise_error RuntimeError, "boom"
    end
    expect(broadcasts.last.at_css('.alert-danger').text).to include "Import failed unexpectedly"
  end
end
