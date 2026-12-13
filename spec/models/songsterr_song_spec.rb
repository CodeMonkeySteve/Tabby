# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SongsterrSong do
  it "derives song attributes from Songsterr's flags, ahead of track names and programs" do
    songsterr_song = described_class.new(data: {
      page: {
        tags: %w[rock],
        tracks: [
          { title: "Lead Vocals", instrumentId: 65, isVocalTrack: true },
          { title: "Distortion Guitar", instrumentId: 30, isBassGuitar: true, tuning: [43, 38, 33, 28] },
          { title: "Drums", instrumentId: 1024, isDrums: true },
          { title: "Rhythm", instrumentId: 30, tuning: [64, 59, 55, 50, 45, 40] },
        ],
      },
      parts: [{ automations: { tempo: [{ measure: 0, bpm: 96 }] } }],
    }.deep_stringify_keys)

    expect(songsterr_song).to have_attributes(tags: %w[rock], tempo: 96, track_types: %w[vocals bass drums guitar])
  end

  it "has no derived attributes without data" do
    expect(described_class.new).to have_attributes(tags: [], tempo: nil, track_types: [], recording_video_id: nil)
  end
end
