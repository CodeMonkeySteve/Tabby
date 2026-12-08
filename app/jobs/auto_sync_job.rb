# frozen_string_literal: true

require 'alpha_tab'
require 'media_tools'

# Finds the sync points of a song's audio from its score (see MediaTools.auto_sync), replacing its current ones, which the
# analysis keeps.  Bars whose sync is doubtful are logged, to check in the player's sync editor.
class AutoSyncJob < SongProcessingJob
  self.tool = :auto_sync
  queue_as :media

  # expected failures, recorded in the analysis rather than raised
  discard_on MediaTools::Error, Nodo::JavaScriptError, ActiveRecord::RecordInvalid

  def perform(_analysis)
    step :sync
  end

private

  def sync
    song = analysis.song
    result = Tempfile.create(%w[notes .json]) do |notes|
      song.score.download { AlphaTab.new.write_played_notes(it.path, notes.path) }
      song.audio.download { MediaTools.auto_sync(it.path, notes.path) { log(it) } }
    end
    result['problems'].each do |problem|
      log("#{problem['bars'].include?('-') ? 'Bars' : 'Bar'} #{problem['bars']}: #{problem['message']}")
    end

    previous_sync_points = song.sync_points
    song.update!(sync_points: result['syncPoints'])
    analysis.update!(details: result.except('syncPoints').merge('previousSyncPoints' => previous_sync_points))
  end
end
