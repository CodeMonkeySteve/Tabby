# frozen_string_literal: true

require 'open3'

# Tabby's Python media tools (lib/media_tools, a uv project whose environment the media worker's image builds), run as commands
module MediaTools
  class Error < StandardError; end

  BIN = Pathname(__dir__).join('media_tools/.venv/bin')
  # The tail of a failed command's stderr, for its error
  ERROR_LINES = 20

  # A transcription's files: the quantized MIDI, the engraved MusicXML, and its result (tempo, meter, sync points...)
  Transcription = Data.define(:midi_path, :musicxml_path, :result)

  # Transcribes a recording's bass into out_dir, its notes moved by transpose semitones (see
  # lib/media_tools/tabby_media/transcribe.py), yielding its progress messages.  Raises MediaTools::Error if it fails.
  def self.transcribe(audio_path, out_dir, model:, dtype:, transpose: 0, &)
    run('tabby-transcribe', audio_path.to_s, out_dir.to_s, '--model', model, '--dtype', dtype, '--transpose', transpose.to_s, &)
    out_dir = Pathname(out_dir)
    Transcription.new(midi_path: out_dir.join('score.mid'), musicxml_path: out_dir.join('score.musicxml'),
                      result: JSON.parse(out_dir.join('result.json').read))
  end

  # Finds a recording's sync points from its score's played notes (written by AlphaTab#write_played_notes, see
  # lib/media_tools/tabby_media/sync.py), yielding its progress messages, and returns them with the runs of bars whose sync is
  # doubtful.  Raises MediaTools::Error if it fails.
  def self.auto_sync(audio_path, notes_path, &)
    Tempfile.create(%w[sync .json]) do |out|
      run('tabby-sync', audio_path.to_s, notes_path.to_s, out.path, &)
      JSON.parse(File.read(out.path))
    end
  end

  def self.run(command, *)
    stderr = []
    status = Open3.popen3(BIN.join(command).to_s, *) do |stdin, stdout, err, thread|
      stdin.close
      reader = Thread.new { err.each_line { stderr = [*stderr, it.chomp].last(ERROR_LINES) } }
      stdout.each_line { yield it.chomp if block_given? }
      reader.join
      thread.value
    end
    status.success? or raise Error, "#{command} failed (#{status}):\n#{stderr.join("\n")}"
  rescue SystemCallError => e
    raise Error, "Can't run #{command}: #{e.message}"
  end
  private_class_method :run
end
