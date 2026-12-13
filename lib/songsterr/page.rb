# frozen_string_literal: true

module Songsterr
  # A Songsterr tab page's song metadata (its embedded state's `meta.current`), e.g. of
  # https://www.songsterr.com/a/wsa/pearl-jam-wma-bass-tab-s2687597
  class Page
    # Songsterr redirects to its own slug if this one differs
    URL = 'https://www.songsterr.com/a/wsa/%<slug>s-tab-s%<song_id>d'

    attr_reader :metadata

    def self.url(song_id:, artist:, title:) = format(URL, slug: "#{artist} #{title}".parameterize, song_id:)

    def initialize(metadata)
      @metadata = metadata
      valid? or raise Error, "Invalid Songsterr song data"
    end

    def song_id = metadata.fetch('songId')
    def revision_id = metadata.fetch('revisionId')
    def image = metadata.fetch('image')
    def title = metadata['title']
    def artist = metadata['artist']
    def tags = metadata['tags'] || []
    def tracks = metadata['tracks'] || []
    def videos = metadata['videos'] || []

    def url = self.class.url(song_id:, artist:, title:)

    # Synced videos of the song's recording, best first: the original, then alternatives (other uploads of the recording, as opposed
    # to 'solo' or 'backing' videos).  The same YouTube video may be listed as both, each with its own sync points.
    def recording_videos
      done = videos.select { it['status'] == 'done' }
      [*done.select { it['feature'].nil? }.first(1), *done.select { it['feature'] == 'alternative' }].uniq { it['id'] }
    end

    def recording_video_ids = recording_videos.pluck('videoId').uniq

  private

    def valid?
      metadata.is_a?(Hash) &&
        [metadata['songId'], metadata['revisionId']].all? { it.is_a?(Integer) && it.positive? } &&
        metadata['image'].is_a?(String) && metadata['title'].is_a?(String) &&
        [metadata['tracks'], metadata['videos']].all? { it.nil? || (it.is_a?(Array) && it.all?(Hash)) }
    end
  end
end
