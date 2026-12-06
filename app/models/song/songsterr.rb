# frozen_string_literal: true

require 'songsterr'
require 'alpha_tab'

module Song::Songsterr
  extend ActiveSupport::Concern

  module ClassMethods
    # Imports a Song from a Songsterr tab page URL, with score, audio, and sync points (see Song.import), into the given song, or
    # else replacing the song imported from the same Songsterr song.  Audio and sync points come from the original recording's
    # video when possible, otherwise from an alternative upload of the recording.  Yields progress messages, which are also
    # logged.  Raises Songsterr::Error or ActiveRecord::RecordInvalid, leaving the database untouched, if the score or a usable
    # recording can't be imported.
    def from_songsterr(url, song: nil, &block)
      log = ->(message) do
        logger.public_send(message.start_with?('Warning:') ? :warn : :info, "Songsterr import #{url}: #{message}")
        block&.call(message)
      end

      page = ::Songsterr::Page.fetch(url)
      videos = page.recording_videos.presence or
        raise ::Songsterr::Error, "#{page.artist} - #{page.title} has no original or alternative recording video"

      log.("Downloading #{page.tracks.size} tracks")
      client = ::Songsterr::Client.new(page)
      parts = client.tracks
      log.("Converting score")
      result = begin
        AlphaTab.new.songsterr_to_gp(page.metadata, parts)
      rescue Nodo::Error => e
        raise ::Songsterr::Error, "Failed to convert score: #{e.message}"
      end
      result['warnings'].each { log.("Warning: unmapped Songsterr data #{it}") }

      Dir.mktmpdir('songsterr') do |dir|
        video_id, sync_points, audio_path = download_recording(client, videos, result['playedBars'], dir, log)
        score_path = Pathname(dir).join("#{page.artist} - #{page.title}.gp".tr('/', '-'))
        score_path.binwrite(result['gp'].unpack1('m'))

        song ||= SongsterrSong.find_by(id: page.song_id)&.song ||
                 songsterr.find_or_initialize_by(title: page.title, artist: page.artist.presence)
        # a song matched by title and artist may have been imported from another Songsterr song, which this replaces
        songsterr_song = song.songsterr_song || song.build_songsterr_song
        songsterr_song.assign_attributes(id: page.song_id, revision_id: page.revision_id,
                                         data: SongsterrSong.data_from(page, parts, video_id))
        import(source: :songsterr, song:, title: page.title, artist: page.artist, tempo: songsterr_song.tempo,
               genres: songsterr_song.tags, track_types: songsterr_song.track_types, sync_points:, score: score_path,
               audio: audio_path, &log)
      end
    rescue ::Songsterr::Error => e
      logger.error("Songsterr import #{url} failed: #{e.message}")
      raise
    end

    # The library's songs for Song::SongsterrMatches, by Songsterr song ID: those imported from them, or else Songsterr imports with
    # the same title and artist (ignoring case), which importing would replace
    def for_songsterr_matches(matches)
      songs = left_joins(:songsterr_song).preload(:songsterr_song, :analyses)
      songs = songs.where(songsterr_song: { id: matches.map(&:song_id) })
                .or(songs.songsterr.where('LOWER(title) IN (?)', matches.map { it.title.downcase }))
                .to_a
      matches.to_h do |match|
        song = songs.find { it.songsterr_song&.id == match.song_id } ||
               songs.find { it.songsterr? && it.title.casecmp?(match.title) && it.artist.to_s.casecmp?(match.artist) }
        [match.song_id, song]
      end.compact
    end

  private

    # Returns the ID, sync points, and downloaded audio of the first video that has both, checking each video's sync points before
    # downloading its audio
    def download_recording(client, videos, played_bars, dir, log)
      failures = videos.map do |video|
        video_id = video.fetch('videoId')
        log.("Fetching sync points for YouTube video #{video_id}")
        sync_warnings = []
        sync_points = ::Songsterr::SyncPoints.build(client.video_points(video), played_bars) { sync_warnings << it }

        log.("Downloading audio from YouTube video #{video_id}")
        audio_path = ::Songsterr::YouTube.download_audio(video_id, dir) { log.("Warning: #{it}") }
        sync_warnings.each { log.("Warning: #{it}") }
        return [video_id, sync_points, audio_path]
      rescue ::Songsterr::Error => e
        log.("Warning: Can't use YouTube video #{video_id}: #{e.message}")
        "#{video_id}: #{e.message}"
      end

      raise ::Songsterr::Error, "No usable recording video:\n#{failures.join("\n")}"
    end
  end
end
