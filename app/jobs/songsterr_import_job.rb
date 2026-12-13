# frozen_string_literal: true

require 'songsterr'

# Imports a Songsterr::Export's score, audio, and sync points into a song (see Song.from_songsterr).  The export is kept as a
# cached upload, as it's too large for the analysis's settings, which are loaded with each song list; it's there for retries
# until the upload cache is cleaned (see CleanUploadCacheJob).
class SongsterrImportJob < SongProcessingJob
  self.tool = :songsterr_import

  # expected failures, recorded in the analysis rather than raised
  discard_on ::Songsterr::Error, ActiveRecord::RecordInvalid

  # Starts importing the export into the song, as .start
  def self.import(song, export)
    start(song, export: ApplicationUploader.upload(StringIO.new(export.to_json), :cache).data)
  end

  def perform(_analysis)
    step :import
  end

private

  def import
    Song.from_songsterr(export, song: analysis.song) { analysis.log!(it) } # which logs it
  end

  def export
    ::Songsterr::Export.parse(ApplicationUploader.uploaded_file(analysis.settings.fetch('export')).read)
  rescue Shrine::FileNotFound
    raise ::Songsterr::Error, "The Songsterr export has expired, so send the song to Tabby again"
  end
end
