# frozen_string_literal: true

require 'alpha_tab'

# Takes a new Guitar Pro 8 (.gp) score's embedded backing track as the song's audio, with the score's sync points for it
module Song::BackingTrack
  extend ActiveSupport::Concern

  # Marcel's first extension for some audio types is obscure, e.g. mpga for MP3
  AUDIO_EXTENSIONS = { 'audio/mpeg' => 'mp3', 'audio/mp4' => 'm4a', 'audio/x-wav' => 'wav' }.freeze

  included do
    before_validation :extract_backing_track, if: ->{ will_save_change_to_score_data? && !will_save_change_to_audio_data? }
  end

  # Attaches the score's backing track as the audio, and sets the sync points from the score, if it has one
  def extract_backing_track
    (score&.extension == 'gp' && errors[:score].empty? && score_attacher.errors.empty?) or return

    Dir.mktmpdir('backing_track') do |dir|
      audio_path = Pathname(dir).join('audio')
      backing_track = score.download { AlphaTab.new.extract_backing_track(it.path, audio_path.to_s) }
      next unless backing_track

      named_path = Pathname(dir).join(backing_track_filename(audio_path))
      audio_path.rename(named_path)
      named_path.open('rb') { self.audio = it }
      self.sync_points = backing_track['syncPoints']
    end
  rescue Nodo::Error, Shrine::FileNotFound => e
    errors.add(:score, "can't be read (#{e.message})")
  end

private

  def backing_track_filename(audio_path)
    type = Marcel::MimeType.for(audio_path)
    extension = AUDIO_EXTENSIONS[type] || Marcel::Magic.new(type).extensions.first || 'bin'
    "#{[artist, title].compact_blank.join(' - ').presence || 'Backing track'}.#{extension}".tr('/', '-')
  end
end
