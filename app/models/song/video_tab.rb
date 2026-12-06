# frozen_string_literal: true

require 'alpha_tab'

# Imports a song read from a tab video by sandbox/video-tab: a directory with its score (score.gp, which names the song), the
# video's audio (audio.json names the file) and sync points (sync_points.json, AlphaTab flat sync points for that audio).
module Song::VideoTab
  extend ActiveSupport::Concern

  class Error < StandardError; end

  module ClassMethods
    # Imports the song (see Song.import), yielding progress messages.  Raises Song::VideoTab::Error or
    # ActiveRecord::RecordInvalid, leaving the database untouched, if a file is missing or unreadable.
    def import_video_tab!(directory, &)
      directory = Pathname(directory)
      score_path, audio_path, sync_path = video_tab_files(directory)
      info = video_tab_score_info(score_path)
      import(source: :video_tab, title: info['title'], artist: info['artist'], tempo: info['tempo'],
             sync_points: JSON.parse(sync_path.read), score: score_path, audio: audio_path, &)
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
