# frozen_string_literal: true

require 'rails_helper'
require 'songsterr'

RSpec.describe Songsterr::Export do
  let(:data) { songsterr_export_data }

  it "parses the browser's export, and serializes it as parsed" do
    export = described_class.parse(data.to_json)
    expect(export.page).to have_attributes(song_id: 1001, title: "Practice Etude")
    expect(export.parts.pluck('instrument')).to eq ["Distortion Guitar", "Electric Bass (finger)", "Drums"]
    expect(export.video_points).to have(3).items
    expect(described_class.parse(export.to_json).as_json).to eq export.as_json
    expect(described_class.parse(data.except('videoPoints').to_json).video_points).to eq []
  end

  it "returns a video's points, matched by Songsterr ID since a YouTube video can be listed more than once" do
    data['videoPoints'].unshift(data['videoPoints'].first.merge('id' => 1, 'feature' => 'alternative', 'points' => [0, 4.24]))
    export = described_class.parse(data.to_json)
    original = export.page.videos.first

    expect(export.video_points_for(original)).to have(24).items
    expect(export.video_points_for(original).first(2)).to eq [0, 2.5]
    expect(export.video_points_for(original.merge('id' => 1))).to eq [0, 4.24]
    expect { export.video_points_for('id' => 2, 'videoId' => 'unknown') }.to raise_error(Songsterr::Error, /video unknown/)
  end

  it "raises on invalid exports" do
    expect { described_class.parse('<html>') }.to raise_error(Songsterr::Error, /Invalid Songsterr export/)
    expect { described_class.parse('[]') }.to raise_error(Songsterr::Error, /Invalid Songsterr export/)
    expect { described_class.parse(data.merge('current' => nil).to_json) }.to raise_error(Songsterr::Error, /song data/)
    expect { described_class.parse(data.merge('parts' => data['parts'].first(2)).to_json) }
      .to raise_error(Songsterr::Error, /2 parts for 3 tracks/)
    expect { described_class.parse(data.merge('parts' => nil).to_json) }.to raise_error(Songsterr::Error, /0 parts for 3 tracks/)
    expect { described_class.parse(data.merge('videoPoints' => [{ 'id' => 1 }]).to_json) }
      .to raise_error(Songsterr::Error, /Invalid Songsterr video points/)
  end
end
