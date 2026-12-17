# frozen_string_literal: true

namespace :video_tab do
  desc "Import songs read from tab videos, replacing earlier video-tab imports with the same title and artist.  Each path is a " \
       "Guitar Pro 8 file with embedded audio, a directory of them, or a song's directory (score.gp, audio, and sync_points.json)"
  task import: :environment do |_task, args|
    paths = args.extras.presence or abort "Usage: bin/rails 'video_tab:import[PATH,...]'"
    paths = paths.flat_map { Song.video_tab_paths(it) }
    failed = paths.count do |path|
      song = Song.import_video_tab!(path) { puts it }
      puts "Imported #{song.artist} - #{song.title}: /p/#{song.slug}"
      false
    rescue Song::VideoTab::Error, ActiveRecord::RecordInvalid => e
      warn "#{path}: #{e.message}"
      true
    end
    puts "Imported #{paths.size - failed} of #{paths.size} songs"
    abort if failed.positive?
  end
end
