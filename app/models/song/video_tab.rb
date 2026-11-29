# frozen_string_literal: true

require 'alpha_tab'

# Imports a song read from a tab video by sandbox/video-tab: a directory with its score (score.gp, which names the song), the
# video's audio (audio.json names the file) and sync points (sync_points.json, AlphaTab flat sync points for that audio).
module Song::VideoTab
  extend ActiveSupport::Concern

  class Error < StandardError; end

  SONGSTERR_SUFFIX = " [Songsterr]"

  module ClassMethods
    # Saves the song, replacing the one with the same title and artist, unless that one was imported from Songsterr: it's kept,
    # renamed with SONGSTERR_SUFFIX, and the new song added just before it in its playlists.  Yields progress messages.  Raises
    # Song::VideoTab::Error or ActiveRecord::RecordInvalid, leaving the database untouched, if a file is missing or unreadable.
    def import_video_tab!(directory, &block)
      directory = Pathname(directory)
      score_path, audio_path, sync_path = video_tab_files(directory)
      info = video_tab_score_info(score_path)
      existing = find_by(title: info['title'], artist: info['artist'].presence)
      kept = existing if existing&.songsterr_song
      song = existing && !kept ? existing : new

      transaction do
        if kept
          block&.call("Renaming the Songsterr import to #{kept.title}#{SONGSTERR_SUFFIX}")
          kept.update!(title: "#{kept.title}#{SONGSTERR_SUFFIX}")
        end
        block&.call("#{song.new_record? ? 'Creating' : 'Replacing'} #{[info['artist'], info['title']].compact_blank.join(' - ')}")
        song.assign_attributes(title: info['title'], artist: info['artist'].presence, tempo: info['tempo'],
                               sync_points: JSON.parse(sync_path.read))
        score_path.open('rb') { song.score = it }
        audio_path.open('rb') { song.audio = it }
        attach_video_tab_cover(song, kept, &block) unless song.cover
        song.save!
        Playlist.insert_before!(song, kept) if kept
      end
      song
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

    # The Songsterr import's cover, else one from the catalogs; the import doesn't depend on it, so failing is only reported
    def attach_video_tab_cover(song, kept)
      if kept&.cover
        kept.cover.open { song.cover = it }
        yield "Copied the Songsterr import's cover art" if block_given?
      elsif (match = song.fetch_cover_art)
        yield "Found cover art for #{match.album} on #{match.source}" if block_given?
      elsif block_given?
        yield "No cover art found"
      end
    rescue ::CoverArt::Error => e
      yield "Can't fetch cover art: #{e.message}" if block_given?
    end
  end
end
