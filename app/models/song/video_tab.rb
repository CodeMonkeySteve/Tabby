# frozen_string_literal: true

require 'alpha_tab'

# Imports a song read from a tab video by sandbox/video-tab: a directory with its score (score.gp, which names the song), the
# video's audio (audio.json names the file) and sync points (sync_points.json, AlphaTab flat sync points for that audio), or a Guitar
# Pro 8 file with both embedded (see Song::BackingTrack).
module Song::VideoTab
  extend ActiveSupport::Concern

  class Error < StandardError; end

  module ClassMethods
    # Imports the song (see Song.import), yielding progress messages.  Raises Song::VideoTab::Error or
    # ActiveRecord::RecordInvalid, leaving the database untouched, if a file is missing or unreadable.
    def import_video_tab!(path, &)
      path = Pathname(path)
      if path.extname == '.gp'
        info = video_tab_score_info(path)
        info['hasBackingTrack'] or raise Error, "#{path} has no backing track"
        media = { score: path }
      else
        score, audio, sync_points = video_tab_files(path)
        info = video_tab_score_info(score)
        media = { score:, audio:, sync_points: JSON.parse(sync_points.read) }
      end
      import(source: :video_tab, title: info['title'], artist: info['artist'], tempo: info['tempo'], **media, &)
    end

    # The songs to import from a path: the Guitar Pro files of a directory of them, or else the path itself
    def video_tab_paths(path)
      path = Pathname(path)
      path.join('score.gp').exist? ? [path] : path.glob('*.gp').sort.presence || [path]
    end

  private

    def video_tab_files(directory)
      audio = directory.join('audio.json')
      paths = [directory.join('score.gp'), (directory.join(JSON.parse(audio.read).fetch('file')) if audio.exist?),
               directory.join('sync_points.json')]
      missing = paths.reject { it&.exist? }
      missing.empty? or raise Error, "#{directory} has no #{missing.map { it ? it.basename : 'audio.json' }.to_sentence}"
      paths
    end

    def video_tab_score_info(path)
      info = AlphaTab.new.score_info(path.to_s)
      info['title'].present? or raise Error, "#{path} has no title"
      info
    rescue Nodo::Error => e
      raise Error, "Can't read #{path}: #{e.message}"
    end
  end
end
