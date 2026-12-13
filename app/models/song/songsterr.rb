# frozen_string_literal: true

require 'songsterr'
require 'alpha_tab'

module Song::Songsterr
  extend ActiveSupport::Concern

  module ClassMethods
    # Imports a Song from a Songsterr::Export, with score, audio, and sync points (see Song.import), into the given song, or else
    # the song for the export's page (see .for_songsterr).  Audio and sync points come from the original recording's video when
    # possible, otherwise from an alternative upload of the recording.  Yields progress messages, which are also logged.  Raises
    # Songsterr::Error or ActiveRecord::RecordInvalid, leaving the database untouched, if the score or a usable recording can't be
    # imported.
    def from_songsterr(export, song: nil, &block)
      page = export.page
      log = ->(message) do
        logger.public_send(message.start_with?('Warning:') ? :warn : :info, "Songsterr import #{page.url}: #{message}")
        block&.call(message)
      end

      videos = page.recording_videos.presence or
        raise ::Songsterr::Error, "#{page.artist} - #{page.title} has no original or alternative recording video"

      log.("Converting score")
      result = begin
        AlphaTab.new.songsterr_to_gp(page.metadata, export.parts)
      rescue Nodo::Error => e
        raise ::Songsterr::Error, "Failed to convert score: #{e.message}"
      end
      result['warnings'].each { log.("Warning: unmapped Songsterr data #{it}") }

      Dir.mktmpdir('songsterr') do |dir|
        video_id, sync_points, audio_path = download_recording(export, videos, result['playedBars'], dir, log)
        score_path = Pathname(dir).join("#{page.artist} - #{page.title}.gp".tr('/', '-'))
        score_path.binwrite(result['gp'].unpack1('m'))

        song ||= for_songsterr(page)
        # a song matched by title and artist may have been imported from another Songsterr song, which this replaces
        songsterr_song = song.songsterr_song || song.build_songsterr_song
        songsterr_song.assign_attributes(id: page.song_id, revision_id: page.revision_id,
                                         data: SongsterrSong.data_from(page, export.parts, video_id))
        import(source: :songsterr, song:, title: page.title, artist: page.artist, tempo: songsterr_song.tempo,
               genres: songsterr_song.tags, track_types: songsterr_song.track_types, sync_points:, score: score_path,
               audio: audio_path, &log)
      end
    rescue ::Songsterr::Error => e
      logger.error("Songsterr import #{export.page.url} failed: #{e.message}")
      raise
    end

    # The library's song for a Songsterr page: the one imported from its song, or else a Songsterr import with the same title and
    # artist (which importing would replace), or else a new one
    def for_songsterr(page)
      SongsterrSong.find_by(id: page.song_id)&.song ||
        songsterr.find_or_initialize_by(title: page.title, artist: page.artist.presence)
    end

  private

    # Returns the ID, sync points, and downloaded audio of the first video that has both, checking each video's sync points before
    # downloading its audio
    def download_recording(export, videos, played_bars, dir, log)
      failures = videos.map do |video|
        video_id = video.fetch('videoId')
        sync_warnings = []
        sync_points = ::Songsterr::SyncPoints.build(export.video_points_for(video), played_bars) { sync_warnings << it }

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
