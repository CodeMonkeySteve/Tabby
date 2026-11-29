# frozen_string_literal: true

namespace :video_tab do
  desc "Import songs read from tab videos (each a directory with score.gp, audio, and sync_points.json), replacing those with " \
       "the same title and artist, but keeping Songsterr imports beside them"
  task import: :environment do |_task, args|
    directories = args.extras.presence or abort "Usage: bin/rails 'video_tab:import[DIRECTORY,...]'"
    failed = directories.count do |directory|
      song = Song.import_video_tab!(directory) { puts it }
      puts "Imported #{song.artist} - #{song.title}: /p/#{song.slug}"
      false
    rescue Song::VideoTab::Error, ActiveRecord::RecordInvalid => e
      warn "#{directory}: #{e.message}"
      true
    end
    abort "#{failed} of #{directories.size} imports failed" if failed.positive?
  end
end
