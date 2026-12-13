# frozen_string_literal: true

require 'songsterr'

# The Songsterr source of an imported song, identified by its Songsterr song ID.  `data` holds what Songsterr says about the
# song other than its score (which is converted to the song's score file), so that Song's attributes derived from it can be
# recalculated:
#
# * `page`: the tab page's metadata (Songsterr::Page#metadata), other than the song and revision IDs
# * `parts`: each track's part (Songsterr::Export#parts), other than its measures and lyrics
# * `recordingVideoId`: the YouTube video the song's audio and sync points came from
#
# Songs imported before this was recorded have no revision ID or data.
class SongsterrSong < ApplicationRecord
  # Part keys that are score details, or redundant with the page
  PART_SCORE_KEYS = %w[measures newLyrics songId revisionId].freeze

  belongs_to :song

  # Builds the data from a Songsterr page, its tracks' parts, and the video used for the recording
  def self.data_from(page, parts, recording_video_id)
    {
      page: page.metadata.except('songId', 'revisionId'),
      parts: parts.map { it.except(*PART_SCORE_KEYS) },
      recordingVideoId: recording_video_id,
    }
  end

  def page = data['page'] || {}
  def parts = data['parts'] || []
  def recording_video_id = data['recordingVideoId']

  def tags = page['tags'] || []

  # The initial tempo of the score
  def tempo = parts.first&.dig('automations', 'tempo', 0, 'bpm')

  # The instrument type of each track, from Songsterr's vocal, bass, and drums flags, which are more reliable than its name and
  # program (e.g. vocal parts are written with sax or clarinet sounds)
  def track_types
    (page['tracks'] || []).map do |track|
      next 'vocals' if track['isVocalTrack']
      next 'bass' if track['isBassGuitar']

      Song::Track.new(name: track['title'], program: track['instrumentId'], percussion: track['isDrums'],
                      strings: track['tuning']&.size).instrument_type.to_s
    end
  end
end
