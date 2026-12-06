class AddSourceToSongs < ActiveRecord::Migration[8.1]
  SONGSTERR_SUFFIX = ' [Songsterr]'

  def up
    create_enum :song_source, %w[upload songsterr video_tab transcription]
    add_column :songs, :source, :enum, enum_type: :song_source, null: false, default: 'upload'

    safety_assured do
      execute "UPDATE songs SET source = 'songsterr' WHERE id IN (SELECT song_id FROM songsterr_songs)"
      # video-tab imports are recognizable only by the file names their directories give the score and audio
      execute <<~SQL
        UPDATE songs SET source = 'video_tab'
        WHERE score_data->'metadata'->>'filename' = 'score.gp' AND audio_data->'metadata'->>'filename' = 'audio.opus'
      SQL
      # the source tells same-titled songs apart, so the suffix goes, but not from their slugs, so URLs keep working
      execute <<~SQL
        UPDATE songs SET title = left(title, -length('#{SONGSTERR_SUFFIX}'))
        WHERE source = 'songsterr' AND title LIKE '%#{SONGSTERR_SUFFIX}'
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        UPDATE songs SET title = title || '#{SONGSTERR_SUFFIX}'
        WHERE source = 'songsterr' AND EXISTS (
          SELECT 1 FROM songs other
          WHERE other.source <> 'songsterr' AND other.title = songs.title AND other.artist IS NOT DISTINCT FROM songs.artist
        )
      SQL
    end
    remove_column :songs, :source
    drop_enum :song_source
  end
end
