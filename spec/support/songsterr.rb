# frozen_string_literal: true

module SongsterrSpecHelper
  # The Practice Etude Songsterr song (spec/fixtures/songsterr) as the browser exports it (see Songsterr::Export)
  def songsterr_export_data
    state = Nokogiri::HTML(file_fixture('songsterr/page.html').read).at_css('script#state').content
    {
      'current' => JSON.parse(state).dig('meta', 'current'),
      'parts' => (0..2).map { JSON.parse(Zlib.gunzip(file_fixture("songsterr/#{it}.json.gz").binread)) },
      'videoPoints' => JSON.parse(file_fixture('songsterr/video_points.json').read),
    }
  end

  def songsterr_export(data = songsterr_export_data)
    Songsterr::Export.new(page: Songsterr::Page.new(data['current']), parts: data['parts'], video_points: data['videoPoints'])
  end
end

RSpec.configure do |config|
  config.include SongsterrSpecHelper
end
