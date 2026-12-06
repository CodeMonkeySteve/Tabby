class AllowSongsWithoutScores < ActiveRecord::Migration[8.1]
  # e.g. a Songsterr import's song until it's imported (see Song's score validation)
  def change
    change_column_null :songs, :score_data, true
  end
end
