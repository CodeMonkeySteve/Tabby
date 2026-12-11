# frozen_string_literal: true

require 'rails_helper'

RSpec.describe TranscriptionJob do
  include ActiveJob::TestHelper

  let(:song) { create(:song, :with_audio, score: nil, title: "Practice Etude", artist: "Tabby") }
  let!(:analysis) { described_class.start(song) }
  let(:sync_points) do
    [{ 'barIndex' => 0, 'barOccurence' => 0, 'barPosition' => 0, 'millisecondOffset' => -250 },
     { 'barIndex' => 1, 'barOccurence' => 0, 'barPosition' => 0, 'millisecondOffset' => 1750 }]
  end

  def transcribe(bars:, semitones: 0)
    allow(MediaTools).to receive(:transcribe) do |audio_path, out_dir, model:, dtype:, transpose:, &log|
      expect(File.binread(audio_path)).to eq file_fixture('empty.mp3').binread
      expect([model, dtype, transpose]).to eq ['medium', 'float32', semitones]
      log.("Transcribing the bass")
      musicxml_path = Pathname(out_dir).join('score.musicxml')
      FileUtils.cp(file_fixture('Transcribed Bass.musicxml'), musicxml_path)
      points = (0..bars).map do |bar|
        { 'barIndex' => bar, 'barOccurence' => 0, 'barPosition' => 0, 'millisecondOffset' => (bar * 2000) - 250 }
      end
      MediaTools::Transcription.new(midi_path: nil, musicxml_path:,
                                    result: { 'model' => model, 'notes' => 9, 'tempo' => 120, 'syncPoints' => points })
    end
  end

  it "transcribes the song's audio into its score, with sync points for the audio" do
    bars = 4
    transcribe(bars:)
    perform_enqueued_jobs

    expect(analysis.reload).to have_attributes(status: 'succeeded', error: nil,
                                               details: { 'model' => 'medium', 'notes' => 9, 'tempo' => 120 })
    expect(analysis.log.pluck('message'))
      .to eq ["Transcribing the bass", "Converting the score", "Fingered for a 4-string bass",
              "Moved 1 note out of the bass's reach by octaves"]
    song.reload
    expect(song.score.original_filename).to eq "Tabby - Practice Etude.gp"
    expect(AlphaTab.new.score_info(song.score.download.path)).to include('title' => "Practice Etude", 'artist' => "Tabby")
    expect(song).to have_attributes(tempo: 120, track_types: %w[bass])
    expect(song.sync_points.first(2)).to eq sync_points
    expect(song.sync_points.size).to eq bars # without the MIDI's closing bar line
  end

  it "transposes the transcription by its setting" do
    analysis.update!(status: :succeeded)
    clear_enqueued_jobs
    described_class.start(song, transpose: -1)
    transcribe(bars: 4, semitones: -1)
    perform_enqueued_jobs
    expect(analysis.reload).to have_attributes(status: 'succeeded', settings: { 'transpose' => -1 })
  end

  it "fails the transcription when the tool fails" do
    allow(MediaTools).to receive(:transcribe).and_raise(MediaTools::Error, "tabby-transcribe failed (exit 1):\nCUDA out of memory")
    perform_enqueued_jobs
    expect(analysis.reload).to have_attributes(status: 'failed', error: "tabby-transcribe failed (exit 1):\nCUDA out of memory")
    expect(song.reload.score).to be_nil
  end

  it "fails the transcription when its score can't be converted" do
    transcribe(bars: 4)
    allow(AlphaTab).to receive(:new).and_return(instance_double(AlphaTab))
    allow(AlphaTab.new).to receive(:musicxml_to_gp).and_raise(Nodo::JavaScriptError.new('message' => "Can't finger Bass"))
    perform_enqueued_jobs
    expect(analysis.reload).to have_attributes(status: 'failed', error: "Can't finger Bass")
    expect(song.reload.score).to be_nil
  end
end
