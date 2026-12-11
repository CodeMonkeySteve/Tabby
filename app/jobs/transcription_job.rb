# frozen_string_literal: true

require 'alpha_tab'
require 'media_tools'

# Transcribes the bass of a song's audio into its score, for a 4, 5 or 6-string bass, with sync points for the audio (see
# MediaTools.transcribe), on the media worker's GPU: Tabby's bass model's notes, with MuScriptor voting on its weaker ones.  The
# settings choose MuScriptor's model size and precision, and how many semitones to transpose the notes by (for a recording tuned
# between semitones, heard a semitone off).
class TranscriptionJob < SongProcessingJob
  DEFAULT_SETTINGS = { model: 'medium', dtype: 'float32', transpose: 0 }.freeze
  TRANSPOSITIONS = -2..2

  self.tool = :transcription
  queue_as :media

  # expected failures, recorded in the analysis rather than raised
  discard_on MediaTools::Error, Nodo::JavaScriptError, ActiveRecord::RecordInvalid

  def perform(_analysis)
    step :transcribe
  end

private

  def transcribe
    song = analysis.song
    settings = DEFAULT_SETTINGS.merge(analysis.settings.symbolize_keys.slice(*DEFAULT_SETTINGS.keys))
    Dir.mktmpdir('transcription') do |dir|
      transcription = song.audio.download { MediaTools.transcribe(it.path, dir, **settings) { log(it) } }

      log("Converting the score")
      score = AlphaTab.new.musicxml_to_gp(transcription.musicxml_path.to_s, song.title, song.artist)
      score['bassStrings'].each { log("Fingered for a #{it}-string bass") }
      moved, dropped = score.values_at('moved', 'dropped')
      log("Moved #{moved} #{'note'.pluralize(moved)} out of the bass's reach by octaves") if moved.positive?
      log("Dropped #{dropped} #{'note'.pluralize(dropped)} from chords the bass can't play") if dropped.positive?
      score_path = Pathname(dir).join("#{[song.artist, song.title].compact_blank.join(' - ')}.gp".tr('/', '-'))
      score_path.binwrite(score['gp'].unpack1('m'))

      result = transcription.result
      score_path.open('rb') { song.score = it }
      # the MIDI's last bar line ends the score, rather than starting a bar of it
      song.update!(tempo: result['tempo'], sync_points: result['syncPoints'].select { it['barIndex'] < score['bars'] })
      analysis.update!(details: result.except('syncPoints'))
    end
  end
end
