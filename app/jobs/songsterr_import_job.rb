# frozen_string_literal: true

require 'songsterr'

# Imports a Songsterr song's score, audio, and sync points into a song (see Song.from_songsterr), with the Song::SongsterrMatch it
# was found by as the settings
class SongsterrImportJob < SongProcessingJob
  self.tool = :songsterr_import

  # expected failures, recorded in the analysis rather than raised
  discard_on ::Songsterr::Error, ActiveRecord::RecordInvalid

  def perform(_analysis)
    step :import
  end

private

  def import
    match = Song::SongsterrMatch.new(**analysis.settings.symbolize_keys)
    Song.from_songsterr(match.url, song: analysis.song) { analysis.log!(it) } # which logs it
  end
end
