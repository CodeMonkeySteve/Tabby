# frozen_string_literal: true

module Song::Import
  extend ActiveSupport::Concern

  module ClassMethods
    # Saves a song with the given attributes (including a title and artist) from a score and audio file, replacing the song (if
    # not given) with the same source, title, and artist.  Without an audio file, the score's backing track is used (see
    # Song::BackingTrack).  A new song (or one without a score yet, like a Songsterr import's) gets the cover of a song with the
    # same title and artist from another source, or else from the catalogs, and is added just before that song in its playlists.
    # Yields progress messages, warnings prefixed with "Warning:".  Raises ActiveRecord::RecordInvalid, leaving the database
    # untouched, if it can't be saved.
    def import(source:, score:, audio: nil, song: nil, **attributes, &log)
      title = attributes.fetch(:title)
      artist = attributes[:artist] = attributes[:artist].presence
      song ||= find_or_initialize_by(source:, title:, artist:)
      other = where(title:, artist:).where.not(source:).where.not(id: song.id).order(:created_at).first
      created = !song.score
      log&.call("#{created ? 'Creating' : 'Replacing'} #{[artist, title].compact.join(' - ')}")

      song.assign_attributes(source:, **attributes)
      Pathname(score).open('rb') { song.score = it }
      Pathname(audio).open('rb') { song.audio = it } if audio
      attach_import_cover(song, other, log) unless song.cover

      transaction do
        song.save!
        Playlist.insert_before!(song, other) if created && other
      end
      song
    end

  private

    # The import doesn't depend on its cover, so failing to fetch one is only a warning
    def attach_import_cover(song, other, log)
      if other&.cover
        other.cover.open { song.cover = it }
        log&.call("Copied the cover art of the #{other.source_text} version")
      else
        log&.call("Searching for cover art")
        if (match = song.fetch_cover_art)
          log&.call("Found cover art for #{match.album} on #{match.source}")
        else
          log&.call("Warning: No cover art found")
        end
      end
    rescue ::CoverArt::Error => e
      log&.call("Warning: Can't fetch cover art: #{e.message}")
    end
  end
end
