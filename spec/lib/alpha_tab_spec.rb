# frozen_string_literal: true

require 'rails_helper'
require 'alpha_tab'
require 'songsterr'

# Reads back the effects the converter maps, from an exported Guitar Pro file
class AlphaTabInspector < AlphaTab
  function :effects, <<~JS
    async (base64) => {
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(Buffer.from(base64, 'base64'), new alphaTab.Settings());
      const staff = score.tracks[0].staves[0];
      const beats = staff.bars.flatMap((bar) => bar.voices[0].beats);
      const note = (index) => beats[index].notes[0];
      return {
        tripletFeels: score.masterBars.map((bar) => bar.tripletFeel),
        repeatCounts: score.masterBars.map((bar) => bar.repeatCount),
        keySignatures: staff.bars.map((bar) => [bar.keySignature, bar.keySignatureType]),
        ghost: note(0).isGhost,
        letRing: note(0).isLetRing,
        harmonics: beats[1].notes.map((note) => [note.harmonicType, note.harmonicValue]),
        noteVibrato: note(2).vibrato,
        beatVibrato: [beats[2].vibrato, beats[3].vibrato],
        chord: staff.chords?.get(beats[0].chordId)?.name ?? null,
        ...(() => {
          const bar = staff.bars[2];
          const [grace, accented, whammy, slide] = bar?.voices[0].beats ?? [];
          if (!bar) return {};
          return {
            grace: grace.graceType,
            accent: accented.notes[0].accentuated,
            leftHandVibrato: accented.notes[0].vibrato,
            text: accented.text,
            crescendo: accented.crescendo,
            whammy: [whammy.hasWhammyBar, whammy.minWhammyPoint?.value],
            slideIn: slide.notes[0].slideInType,
            barLineRight: bar.barLineRight,
          };
        })(),
        logLevel: alphaTab.Logger.logLevel,
      };
    }
  JS

  function :version5, <<~JS
    async (base64) => {
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(Buffer.from(base64, 'base64'), new alphaTab.Settings());
      const beats = score.tracks[0].staves[0].bars[0].voices[0].beats;
      return {
        tempos: score.masterBars.map((bar) => bar.tempoAutomations.map((automation) => automation.value)),
        beats: beats.map((beat) => ({
          dots: beat.dots, dynamics: beat.dynamics, vibrato: beat.notes[0]?.vibrato ?? null,
          harmonic: beat.notes[0]?.harmonicType ?? null, harmonicValue: beat.notes[0]?.harmonicValue ?? null,
          fade: beat.fade, accent: beat.notes[0]?.accentuated ?? null,
          slideOut: beat.notes[0]?.slideOutType ?? null, tremoloMarks: beat.tremoloPicking?.marks ?? null,
          grace: beat.graceType, pickStroke: beat.pickStroke,
        })),
      };
    }
  JS

  function :voices, <<~JS
    async (base64) => {
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(Buffer.from(base64, 'base64'), new alphaTab.Settings());
      return score.tracks[0].staves[0].bars.map((bar) => bar.voices.map((voice) => voice.isEmpty ? 'empty' : voice.beats.length));
    }
  JS

  function :techniques, <<~JS
    async (base64) => {
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(Buffer.from(base64, 'base64'), new alphaTab.Settings());
      return score.tracks[0].staves[0].bars[0].voices[0].beats.map((beat) => ({
        slap: beat.slap, pop: beat.pop, tap: beat.tap, brush: [beat.brushType, beat.brushDuration], pickStroke: beat.pickStroke,
        rasgueado: beat.rasgueado, wah: beat.wahPedal, tremoloMarks: beat.tremoloPicking?.marks ?? null,
        vibrato: beat.notes[0].vibrato,
        trillFret: beat.notes[0].isTrill ? beat.notes[0].trillFret : null,
        slide: [beat.notes[0].slideInType, beat.notes[0].slideOutType],
      }));
    }
  JS

  function :fermatas, <<~JS
    async (base64) => {
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(Buffer.from(base64, 'base64'), new alphaTab.Settings());
      return score.masterBars.map((bar) =>
        [...(bar.fermata ?? [])].map(([offset, fermata]) => [offset, fermata.type, fermata.length]));
    }
  JS

  function :clefs, <<~JS
    async (base64) => {
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(Buffer.from(base64, 'base64'), new alphaTab.Settings());
      return score.tracks.map((track) => track.staves[0].bars.map((bar) => bar.clef));
    }
  JS

  function :accidental_modes, <<~JS
    async (base64) => {
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(Buffer.from(base64, 'base64'), new alphaTab.Settings());
      return score.tracks[0].staves[0].bars[0].voices[0].beats.map((beat) => beat.notes[0].accidentalMode);
    }
  JS
end

# Reads back a converted transcription's bass track
class TranscriptionInspector < AlphaTab
  function :bass, <<~JS
    async (base64) => {
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(Buffer.from(base64, 'base64'), new alphaTab.Settings());
      const track = score.tracks[0];
      const staff = track.staves[0];
      const notes = staff.bars.flatMap((bar) => bar.voices.flatMap((voice) => voice.beats.flatMap((beat) => beat.notes)));
      return {
        title: score.title, artist: score.artist, name: track.name, tuning: staff.tuning, clefs: staff.bars.map((bar) => bar.clef),
        notes: notes.map((note) => [note.string, note.fret, note.realValue]),
        ties: notes.flatMap((note, i) => (note.tieDestination ? [[i, notes.indexOf(note.tieDestination)]] : [])),
      };
    }
  JS
end

RSpec.describe AlphaTab do
  let(:alpha_tab) { described_class.new }
  let(:page) { Songsterr::Page.new(file_fixture('songsterr/page.html').read) }
  let(:parts) { (0..2).map { JSON.parse(Zlib.gunzip(file_fixture("songsterr/#{it}.json.gz").binread)) } }

  def rest_measure(**options)
    whole_rest = { 'type' => 1, 'duration' => [1, 1], 'rest' => true, 'notes' => [{ 'rest' => true }] }
    { 'voices' => [{ 'beats' => [whole_rest] }], **options }
  end

  describe '#score_info' do
    %w[musicxml mxl].each do |extension|
      it "reads a MusicXML score (.#{extension})" do
        info = alpha_tab.score_info(file_fixture("Practice Etude.#{extension}").to_s)
        # AlphaTab's MusicXML importer turns the title's spaces into non-breaking spaces
        expect(info).to include('title' => /\APractice[[:space:]]Etude\z/, 'artist' => "Tabby", 'tempo' => 96)
        expect(info['tracks'].pluck('name', 'isPercussion', 'stringCount')).to eq [["Piano", false, 0], ["Guitar", false, 6]]
        expect(info['tracks'].map { Song::Track.from_info(it).instrument_type }).to eq %i[keys guitar]
      end
    end
  end

  describe '#musicxml_to_gp' do
    # The transcription (with an F on the E string for its low B), its bars repeated a number of times, with its first notes moved
    # to strings and frets (of MuseScore's 5-string bass), each with another note played with it on the same string, if a fret is
    # given for it
    def convert(*positions, chord_fret: nil, times: 1)
      index = -1
      xml = file_fixture('Transcribed Bass.musicxml').read.sub(%r{<string>5</string>\s*<fret>0</fret>}, '<string>4</string><fret>1</fret>')
      xml = xml.sub(%r{(<measure .*</measure>)}m) { it * times }
      xml = xml.gsub(%r{<string>\d+</string>\s*<fret>\d+</fret>.*?</note>}m) do |note|
        string, fret = positions[index += 1]
        next note unless string

        chord = chord_fret && "<note><chord/><pitch><step>C</step><octave>2</octave></pitch><duration>1</duration>" \
                              "<voice>1</voice><type>16th</type><notations><technical><string>#{string}</string>" \
                              "<fret>#{chord_fret}</fret></technical></notations></note>"
        "<string>#{string}</string><fret>#{fret}</fret></technical></notations></note>#{chord}"
      end
      Tempfile.create(%w[transcription .musicxml]) do |file|
        file.write(xml)
        file.close
        result = alpha_tab.musicxml_to_gp(file.path, "Another One Bites the Dust", "Queen")
        [result.except('gp'), TranscriptionInspector.new.bass(result['gp'])]
      end
    end

    it "converts a transcription's MusicXML into a Guitar Pro 7 score, fingering its bass for a 4-string" do
      result, bass = convert([4, 1]) # F, on the E string
      expect(result).to eq('bars' => 4, 'bassStrings' => [4], 'moved' => 0, 'dropped' => 0)
      expect(bass).to include('title' => "Another One Bites the Dust", 'artist' => "Queen", 'name' => "Bass", 'tuning' => [43, 38, 33, 28])
      expect(bass['clefs']).to eq [3] * 4 # AlphaTab's Clef.F4
      expect(bass['notes'].size).to eq 13
      expect(bass['notes'].first(3)).to eq [[1, 1, 29], [1, 4, 32], [1, 1, 29]]
      expect(bass['notes']).to all(satisfy { |string, fret, _| string.between?(1, 4) && fret.between?(0, 5) })
    end

    it "ties the notes MuseScore ties" do
      xml = file_fixture('Transcribed Bass.musicxml').read
      # MuseScore's ties of two notes of a pitch (the F's starting bar 3), written as both sound and notation
      ties = { 3 => 'start', 4 => 'stop' }
      index = -1
      xml = xml.gsub(%r{<note[ >].*?</note>}m) do |note|
        next note unless note.include?('<pitch>') && (type = ties[index += 1])

        note.sub('<duration>', %(<tie type="#{type}"/><duration>)).sub('<technical>', %(<tied type="#{type}"/><technical>))
      end
      Tempfile.create(%w[transcription .musicxml]) do |file|
        file.write(xml)
        file.close
        bass = TranscriptionInspector.new.bass(alpha_tab.musicxml_to_gp(file.path, "Tied", "")['gp'])
        expect(bass['ties']).to eq [[3, 4]]
        expect(bass['notes'][3]).to eq bass['notes'][4]
      end
    end

    it "uses a 5 or 6-string for enough notes beyond a 4-string's reach, moving fewer by octaves into it" do
      low_b = [5, 0]
      result, bass = convert(low_b)
      expect(result).to include('bassStrings' => [4], 'moved' => 1)
      expect(bass['notes'].first).to eq [2, 2, 35]
      result, bass = convert(*[low_b] * 4)
      expect(result).to include('bassStrings' => [5], 'moved' => 0)
      expect(bass).to include('tuning' => [43, 38, 33, 28, 23])
      expect(bass['notes'].first).to eq [1, 0, 23]

      high_g_sharp = [1, 25] # beyond the G string's top fret
      result, bass = convert(high_g_sharp)
      expect(result).to include('bassStrings' => [4], 'moved' => 1)
      expect(bass['notes'].first).to eq [4, 13, 56]
      result, bass = convert(*[high_g_sharp] * 4)
      expect(result).to include('bassStrings' => [6], 'moved' => 0)
      expect(bass).to include('tuning' => [48, 43, 38, 33, 28, 23])
      expect(bass['notes'].first).to eq [6, 20, 68]

      result, = convert(*[low_b] * 4, times: 8) # under 5% of the notes
      expect(result).to include('bassStrings' => [4], 'moved' => 4)

      result, bass = convert(*[[1, 30]] * 4) # C#, beyond even the C string's top fret
      expect(result).to include('bassStrings' => [6], 'moved' => 4)
      expect(bass['notes'].first.last).to eq 61
    end

    it "uses more strings for enough chords that need them, dropping the higher notes of fewer" do
      f_and_f_sharp = [4, 1] # with F# (fret 2): both only on a 4-string's E string
      result, bass = convert(f_and_f_sharp, chord_fret: 2)
      expect(result).to include('bassStrings' => [4], 'dropped' => 1)
      expect(bass['notes'].size).to eq 13
      expect(bass['notes'].first.last).to eq 29
      result, bass = convert(*[f_and_f_sharp] * 4, chord_fret: 2)
      expect(result).to include('bassStrings' => [5], 'dropped' => 0)
      expect(bass['notes'].size).to eq 17
      result, = convert(*[f_and_f_sharp] * 4, chord_fret: 2, times: 8) # under 5% of the beats
      expect(result).to include('bassStrings' => [4], 'dropped' => 4)
    end
  end

  describe '#songsterr_to_gp' do
    it "converts Songsterr tracks into a Guitar Pro 7 score" do
      parts[0]['measures'][0]['tempo'] = { 'bpm' => 96, 'type' => 4 }
      result = alpha_tab.songsterr_to_gp(page.metadata, parts)

      Tempfile.create(['score', '.gp'], binmode: true) do |file|
        file.write(result['gp'].unpack1('m'))
        file.flush
        info = alpha_tab.score_info(file.path)
        expect(info).to include('title' => "Practice Etude", 'artist' => "Tabby", 'tempo' => 96)
        expect(info['tracks'].pluck('name')).to eq ["Distortion Guitar", "Electric Bass (finger)", "Drums"]
        expect(info['tracks'].pluck('isPercussion', 'stringCount')).to eq [[false, 6], [false, 4], [true, 0]]
        expect(info['tracks'].map { Song::Track.from_info(it).instrument_type }).to eq %i[guitar bass drums]
      end
      expect(result['playedBars']).to have(24).items
      expect(result['playedBars'].first(2)).to eq [[0, 0], [1, 0]]
      expect(result['warnings']).to eq []
    end

    it "expands repeats and alternate endings into played bars" do
      repeats = JSON.parse(file_fixture('songsterr/repeats.json').read)
      result = alpha_tab.songsterr_to_gp(page.metadata, [repeats])
      expect(result['playedBars']).to eq [[0, 0], [1, 0], [2, 0], [3, 0], [1, 1], [2, 1], [4, 0], [5, 0]]
    end

    it "repeats as many times as the alternate endings need, like Songsterr, even when the repeat count is lower" do
      repeats = JSON.parse(file_fixture('songsterr/repeats.json').read)
      repeats['measures'][3]['alternateEnding'] = [1, 2, 3]
      repeats['measures'][4]['alternateEnding'] = [4]
      result = alpha_tab.songsterr_to_gp(page.metadata, [repeats])
      expect(result['playedBars']).to eq [
        [0, 0], [1, 0], [2, 0], [3, 0], [1, 1], [2, 1], [3, 1], [1, 2], [2, 2], [3, 2], [1, 3], [2, 3], [4, 0], [5, 0]
      ]
      expect(AlphaTabInspector.new.effects(result['gp'])['repeatCounts']).to eq [0, 0, 0, 4, 0, 0]
    end

    it "maps fermatas, on notes and rests" do
      fermata = ->(type) { { 'fermata' => { 'type' => type, 'length' => 0.51 } } }
      quarter = { 'type' => 4, 'duration' => [1, 4] }
      part = {
        'instrumentId' => 34, 'strings' => 4, 'tuning' => [43, 38, 33, 28],
        'measures' => [
          { 'signature' => [4, 4], 'voices' => [{ 'beats' => [
            { 'type' => 2, 'duration' => [1, 2], 'notes' => [{ 'fret' => 5, 'string' => 2 }], **fermata.('short') },
            quarter.merge('rest' => true, **fermata.('medium')),
            quarter.merge('rest' => true, **fermata.('long'))
          ] }] }
        ]
      }
      result = alpha_tab.songsterr_to_gp({ 'title' => "Fermatas", 'tracks' => [{ 'title' => "Bass" }] }, [part])

      expect(result['warnings']).to eq []
      # by tick offset (960 per quarter note); AlphaTab FermataType values: Short, Medium, Long
      expect(AlphaTabInspector.new.fermatas(result['gp'])).to eq [[[0, 0, 0.51], [1920, 1, 0.51], [2880, 2, 0.51]]]
    end

    it "spells notes as Songsterr does, warning about spellings that don't match the note's pitch" do
      # spn is [step (C = 0), accidental, octave]; the high E string's frets 4 and 3 are G♯4/A♭4 and G4
      spelled = ->(fret, spn) do
        { 'type' => 4, 'duration' => [1, 4], 'notes' => [{ 'fret' => fret, 'string' => 0, 'spn' => spn }] }
      end
      part = {
        'instrumentId' => 54, 'strings' => 6, 'tuning' => [64, 59, 55, 50, 45, 40],
        'measures' => [
          { 'signature' => [5, 4], 'voices' => [{ 'beats' => [
            spelled.(4, [4, 1, 4]), spelled.(4, [5, -1, 4]), spelled.(3, [4, 0, 4]), spelled.(3, [3, 2, 4]), spelled.(3, [0, 0, 4])
          ] }] }
        ]
      }
      result = alpha_tab.songsterr_to_gp({ 'title' => "Spelling", 'tracks' => [{ 'title' => "Voice" }] }, [part])
      # AlphaTab NoteAccidentalMode values: Default, ForceSharp, ForceFlat, ForceDoubleSharp
      model = { default: 0, sharp: 3, flat: 5, double_sharp: 4 }

      expect(AlphaTabInspector.new.accidental_modes(result['gp']))
        .to eq [model[:sharp], model[:flat], model[:default], model[:double_sharp], model[:default]]
      expect(result['warnings']).to eq ["note.spn=[0,0,4] for pitch 67 (1×)"]
    end

    it "maps Songsterr notation effects" do
      beat = ->(notes, **options) { { 'type' => 4, 'duration' => [1, 4], 'notes' => notes, **options } }
      part = {
        'instrumentId' => 27, 'strings' => 6, 'tuning' => [64, 59, 55, 50, 45, 40],
        'measures' => [
          { 'signature' => [4, 4], 'tripletFeel' => '16th',
            'keySignature' => { 'accidentalCount' => -3, 'mode' => 'major', 'transposeAs' => 'b' },
            'voices' => [{ 'beats' => [
              beat.([{ 'fret' => 5, 'string' => 2, 'ghost' => true }],
                    'letRing' => true, 'chord' => { 'text' => "Asus2", 'width' => 39 }),
              beat.([{ 'fret' => 5, 'string' => 2, 'harmonic' => 'artificial', 'harmonicFret' => 12 },
                     { 'fret' => 6, 'string' => 3, 'harmonic' => 'tapped', 'harmonicFret' => 12 }]),
              beat.([{ 'fret' => 5, 'string' => 2 }], 'vibrato' => true),
              beat.([{ 'fret' => 5, 'string' => 2 }], 'vibratoWithTremoloBar' => 'wide')
            ] }] },
          rest_measure('repeat' => 3),
          { 'doubleBarline' => true, 'tripletFeel' => 'off',
            'keySignature' => { 'accidentalCount' => 1, 'mode' => 'minor', 'transposeAs' => '#' },
            'voices' => [{ 'beats' => [
              { 'type' => 64, 'duration' => [1, 64], 'graceNote' => 'onBeat', 'notes' => [{ 'fret' => 3, 'string' => 2 }] },
              beat.([{ 'fret' => 5, 'string' => 2, 'accentuated' => 2, 'leftHandVibrato' => 'wide' }],
                    'text' => { 'text' => "w/ flanger", 'width' => 60 }, 'gradualVelocity' => 'crescendo'),
              beat.([{ 'fret' => 5, 'string' => 2 }],
                    'tremoloBar' => { 'tone' => 0,
                                      'points' => [{ 'position' => 0, 'tone' => 0 }, { 'position' => 60, 'tone' => -50 }] }),
              beat.([{ 'fret' => 5, 'string' => 2, 'slide' => 'below' }]),
              beat.([{ 'fret' => 5, 'string' => 2 }])
            ] }] },
          rest_measure
        ]
      }
      result = alpha_tab.songsterr_to_gp({ 'title' => "Effects", 'tracks' => [{ 'title' => "Guitar" }] }, [part])
      # AlphaTab enum values
      model = { no_triplet_feel: 0, triplet16th: 1, artificial: 2, tap: 4, slight: 1, wide: 2, on_beat: 1, heavy: 2, crescendo: 1,
                from_below: 1, light_light: 7, error: 4 }

      expect(result['warnings']).to eq []
      expect(AlphaTabInspector.new.effects(result['gp'])).to eq(
        'tripletFeels' => model.values_at(:triplet16th, :triplet16th, :no_triplet_feel, :no_triplet_feel),
        'repeatCounts' => [0, 3, 0, 0],
        'keySignatures' => [[-3, 0], [-3, 0], [1, 1], [1, 1]], # E♭ major, then E minor
        'ghost' => true, 'letRing' => true, 'harmonics' => [[model[:artificial], 12], [model[:tap], 12]],
        'noteVibrato' => model[:slight], 'beatVibrato' => [0, model[:wide]], 'chord' => "Asus2",
        'grace' => model[:on_beat], 'accent' => model[:heavy], 'leftHandVibrato' => model[:wide], 'text' => "w/ flanger",
        'crescendo' => model[:crescendo], 'whammy' => [true, -2], 'slideIn' => model[:from_below],
        'barLineRight' => model[:light_light],
        'logLevel' => model[:error],
      )
    end

    it "converts dead notes that have no fret" do
      dead_notes = [0, 1, 2].map { { 'string' => it, 'dead' => true } }
      part = {
        'instrumentId' => 30, 'strings' => 6, 'tuning' => [64, 59, 55, 50, 45, 40],
        'measures' => [
          { 'signature' => [4, 4], 'voices' => [{ 'beats' => [{ 'type' => 1, 'duration' => [1, 1], 'notes' => dead_notes }] }] }
        ]
      }
      result = alpha_tab.songsterr_to_gp({ 'title' => "Dead notes", 'tracks' => [{ 'title' => "Guitar" }] }, [part])
      expect(result['gp']).to be_present
      expect(result['warnings']).to eq []
    end

    it "maps Songsterr picking techniques" do
      beat = ->(**options) { { 'type' => 4, 'duration' => [1, 4], 'notes' => [{ 'fret' => 5, 'string' => 2 }], **options } }
      part = {
        'instrumentId' => 36, 'strings' => 4, 'tuning' => [43, 38, 33, 28],
        'measures' => [{ 'signature' => [8, 4], 'voices' => [{ 'beats' => [
          beat.('slapping' => true, 'pickStroke' => 'down',
                'notes' => [{ 'fret' => 5, 'string' => 2, 'wideVibrato' => true, 'slide' => 'belowlegato' }]),
          beat.('brushStroke' => { 'direction' => 'down', 'duration' => 30, 'shift' => 100 }, 'upStroke' => 1, 'popping' => true),
          beat.('brushStroke' => { 'direction' => 'up', 'duration' => 60, 'shift' => 100 }, 'downStroke' => 1),
          beat.('tremolo' => [1, 32], 'tapping' => true, 'arpeggio' => { 'direction' => 'up', 'duration' => 60, 'shift' => 100 },
                'notes' => [{ 'fret' => 5, 'string' => 2, 'trill' => { 'auxiliaryFret' => 7, 'speed' => 62 } }]),
          beat.('wahwah' => 'open', 'notes' => [{ 'string' => 2, 'dead' => true, 'pickScrape' => 'down' }]),
          beat.('arpeggio' => { 'direction' => 'down', 'duration' => 240, 'shift' => 100 }, 'downArpeggio' => 1,
                'notes' => [{ 'fret' => 5, 'string' => 2, 'pickScrape' => 'up' }]),
          # slides in and then out are named by joining their in and out slides
          beat.('hasRasgueado' => true, 'upStroke' => 1, 'notes' => [{ 'fret' => 5, 'string' => 2, 'slide' => 'belowshift' }]),
          beat.('wahwah' => 'closed', 'notes' => [{ 'fret' => 5, 'string' => 2, 'slide' => 'abovedownwards' }])
        ] }] }]
      }
      result = alpha_tab.songsterr_to_gp({ 'title' => "Techniques", 'tracks' => [{ 'title' => "Bass" }] }, [part])
      none = { 'slap' => false, 'pop' => false, 'tap' => false, 'brush' => [0, 0], 'pickStroke' => 0, 'rasgueado' => 0,
               'wah' => 0, 'tremoloMarks' => nil, 'vibrato' => 0, 'slide' => [0, 0], 'trillFret' => nil }

      expect(result['warnings']).to eq []
      expect(AlphaTabInspector.new.techniques(result['gp'])).to eq [
        # PickStroke.Down, VibratoType.Wide, SlideInType.IntoFromBelow + SlideOutType.Legato
        none.merge('slap' => true, 'pickStroke' => 2, 'vibrato' => 2, 'slide' => [1, 2]),
        none.merge('brush' => [2, 30], 'pickStroke' => 1, 'pop' => true), # BrushDown, PickStroke.Up
        none.merge('brush' => [1, 60], 'pickStroke' => 2), # BrushUp, PickStroke.Down
        none.merge('tremoloMarks' => 3, 'tap' => true, 'brush' => [3, 60], 'trillFret' => 7), # ArpeggioUp
        none.merge('slide' => [0, 5], 'wah' => 1), # SlideOutType.PickSlideDown, WahPedal.Open
        none.merge('slide' => [0, 6], 'brush' => [4, 240]), # SlideOutType.PickSlideUp, ArpeggioDown
        # SlideInType.IntoFromBelow + SlideOutType.Shift, Rasgueado.Ii, PickStroke.Up
        none.merge('slide' => [1, 1], 'rasgueado' => 1, 'pickStroke' => 1),
        none.merge('slide' => [2, 4], 'wah' => 2) # SlideInType.IntoFromAbove + SlideOutType.OutDown, WahPedal.Closed
      ]
    end

    it "converts Songsterr's older (version 5) track format" do
      beat = ->(notes, **options) { { 'type' => 4, 'duration' => [1, 4], 'notes' => notes, **options } }
      note = { 'fret' => 5, 'string' => 2 }
      part = {
        'version' => 5, 'instrumentId' => 27, 'strings' => 6, 'tuning' => [64, 59, 55, 50, 45, 40],
        # measure numbers in automations are 1-based, like measure.index
        'automations' => { 'tempo' => [{ 'measure' => 1, 'position' => 0, 'type' => 4, 'bpm' => 97 },
                                       { 'measure' => 2, 'position' => 0, 'type' => 4, 'bpm' => 120 }] },
        'measures' => [
          { 'index' => 1, 'signature' => [4, 4], 'voices' => [{ 'beats' => [
            { 'type' => 8, 'dotted' => true, 'duration' => [3, 16], 'tempo' => { 'type' => 4, 'bpm' => 97 },
              'notes' => [note.merge('velocity' => 'mp', 'accentuated' => true, 'slide' => 'unknown')] },
            { 'type' => 16, 'duration' => [1, 16], 'notes' => [note.merge('grace' => true)] },
            beat.([note.merge('harmonic' => 'artificial', 'harmonicData' => { 'type' => 'ah', 'shift' => 19 })],
                  'wideVibrato' => true, 'pickStroke' => true, 'fadeIn' => true),
            beat.([note], 'harmonic' => true),
            beat.([note.merge('tremolo' => true, 'trill' => true)])
          ] }] },
          rest_measure('index' => 2),
          rest_measure('index' => 3)
        ]
      }
      result = alpha_tab.songsterr_to_gp({ 'title' => "Version 5", 'tracks' => [{ 'title' => "Guitar" }] }, [part])
      # AlphaTab enum values
      model = { mp: 3, wide: 2, natural: 1, artificial: 2, normal: 1, fade_in: 1 }
      plain = { 'dots' => 0, 'dynamics' => model[:mp], 'vibrato' => 0, 'harmonic' => 0, 'harmonicValue' => 0, 'fade' => 0,
                'accent' => 0, 'slideOut' => 0,
                'tremoloMarks' => nil, 'grace' => 0, 'pickStroke' => 0 }

      # trills have no trill fret in this format, so can't be converted, and pick strokes have no direction, so are ignored
      expect(result['warnings']).to eq ["note.trill (1×)"]
      expect(AlphaTabInspector.new.version5(result['gp'])).to eq(
        'tempos' => [[97], [120], []],
        'beats' => [
          plain.merge('dots' => 1, 'accent' => model[:normal]),
          plain,
          plain.merge('vibrato' => model[:wide], 'harmonic' => model[:artificial], 'harmonicValue' => 19, 'fade' => model[:fade_in]),
          plain.merge('harmonic' => model[:natural], 'harmonicValue' => 5), # at the note's fret
          plain.merge('tremoloMarks' => 3)
        ]
      )
    end

    it "changes clefs where measures do, defaulting to the instrument's clef" do
      tracks = [{ 'title' => "Strings" }, { 'title' => "Bass", 'isBassGuitar' => true }]
      strings = {
        'instrumentId' => 50, 'strings' => 6, 'tuning' => [64, 59, 55, 50, 45, 40],
        'measures' => [rest_measure('signature' => [4, 4], 'clef' => 'F4'), rest_measure, rest_measure('clef' => 'G2'), rest_measure]
      }
      bass = { 'instrumentId' => 33, 'strings' => 4, 'tuning' => [43, 38, 33, 28], 'measures' => Array.new(4) { rest_measure } }
      result = alpha_tab.songsterr_to_gp({ 'title' => "Clefs", 'tracks' => tracks }, [strings, bass])

      expect(result['warnings']).to eq []
      # AlphaTab Clef values: F4 = 3, G2 = 4
      expect(AlphaTabInspector.new.clefs(result['gp'])).to eq [[3, 3, 4, 4], [3, 3, 3, 3]]
    end

    it "converts tracks whose bars have different numbers of voices, or rest voices without beats" do
      whole = ->(fret) { { 'type' => 1, 'duration' => [1, 1], 'notes' => [{ 'fret' => fret, 'string' => 2 }] } }
      part = {
        'instrumentId' => 27, 'strings' => 6, 'tuning' => [64, 59, 55, 50, 45, 40],
        'measures' => [
          { 'signature' => [4, 4], 'voices' => [{ 'beats' => [whole.(5)] }] },
          { 'voices' => [{ 'beats' => [whole.(5)] }, { 'beats' => [whole.(7)] }] },
          { 'voices' => [{ 'beats' => [whole.(5)] }] },
          { 'voices' => [{ 'beats' => [whole.(5)] }, { 'rest' => true }] }
        ]
      }
      result = alpha_tab.songsterr_to_gp({ 'title' => "Voices", 'tracks' => [{ 'title' => "Guitar" }] }, [part])
      expect(AlphaTabInspector.new.voices(result['gp'])).to eq [[1, 'empty'], [1, 1], [1, 'empty'], [1, 'empty']]
      expect(result['warnings']).to eq []
    end

    it "reports Songsterr keys it doesn't map" do
      part = parts[1].deep_dup
      part['measures'][0]['voices'][0]['beats'][0]['notes'][0]['unknownEffect'] = true
      expect(alpha_tab.songsterr_to_gp(page.metadata, [part])['warnings']).to eq ["note.unknownEffect (1×)"]
    end
  end
end
