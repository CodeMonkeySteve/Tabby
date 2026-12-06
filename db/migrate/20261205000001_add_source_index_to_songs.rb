class AddSourceIndexToSongs < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # imports replace the song with the same source, title, and artist, while uploads may repeat them
  def change
    add_index :songs, %i[source title artist], unique: true, nulls_not_distinct: true, where: "source <> 'upload'",
                                                algorithm: :concurrently
  end
end
