class CreateSongAnalyses < ActiveRecord::Migration[8.1]
  def change
    create_enum :song_analysis_tool, %w[songsterr_import transcription auto_sync video_tab]
    create_enum :song_analysis_status, %w[queued running succeeded failed]

    # the foreign key only briefly blocks writes to songs, since the table is new (and so empty)
    safety_assured do
      # a background tool's processing of a song (see SongProcessingJob)
      create_table :song_analyses, id: :uuid, default: ->{ 'uuidv7()' } do |t|
        t.references :song, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
        t.enum :tool, enum_type: :song_analysis_tool, null: false
        t.enum :status, enum_type: :song_analysis_status, null: false, default: 'queued'
        t.string :step # the job's current step
        t.jsonb :settings, null: false, default: {} # the tool's options
        t.jsonb :details, null: false, default: {} # the tool's results
        t.jsonb :log, null: false, default: [] # the latest progress messages (see SongAnalysis::LOG_LIMIT)
        t.text :error

        t.timestamps
        t.index %i[song_id tool], unique: true
      end
    end
  end
end
