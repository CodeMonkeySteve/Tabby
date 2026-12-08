async (path, title, artist) => {
  // the app's own modules (and the AlphaTab they share), through the importmap resolver registered in AlphaTab's script
  const alphaTab = await nodo.import('@coderline/alphatab');
  const { default: TrackTab, openPitch, MAX_FRET } = await nodo.import('lib/track_tab');
  const { optimizers, DEFAULT_OPTIMIZER } = await nodo.import('lib/fingering');

  // standard bass tunings by string count: E A D G, B E A D G, and B E A D G C
  const BASS_TUNINGS = { 4: [43, 38, 33, 28], 5: [43, 38, 33, 28, 23], 6: [48, 43, 38, 33, 28, 23] };
  // the lowest and highest pitches a tuning reaches
  const reach = tuning => [tuning.at(-1), tuning[0] + MAX_FRET];
  const BASS_PROGRAMS = { first: 32, last: 39 };  // General MIDI's basses

  const settings = new alphaTab.Settings();
  const fileData = await fs.promises.readFile(path);
  const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(fileData), settings);
  score.title = title;
  score.artist = artist || '';

  // MuseScore writes a bass's tab tuning at its written pitch, an octave above its sounding pitch, which AlphaTab plays
  for (const staff of score.tracks.flatMap(track => track.staves)) {
    if (staff.displayTranspositionPitch === -12) staff.stringTuning.tunings = staff.tuning.map(pitch => pitch - 12);
  }

  // MuseScore engraves a bass on a 5-string, so bass tracks are fingered on the fewest strings that can play their notes instead:
  // 4, or 5 for notes below the low E, or 6 for notes beyond the G string's top fret, or more if notes played together need more
  // strings.  Notes out of even a 6-string's reach are moved by octaves into it.
  const tunings = [];
  let moved = 0;
  for (const track of score.tracks) {
    const program = track.playbackInfo.program;
    if (program < BASS_PROGRAMS.first || program > BASS_PROGRAMS.last || !TrackTab.isStringed(track)) continue;

    const notes = track.staves.flatMap(staff => staff.bars.flatMap(bar => bar.voices.flatMap(voice => voice.beats.flatMap(
      beat => beat.notes.map(note => ({ note, pitch: note.fret + openPitch(staff.tuning, note.string) }))))));
    const pitches = notes.map(({ pitch }) => pitch);
    const [lowestOf4, highestOf4] = reach(BASS_TUNINGS[4]);
    const fewest = Math.max(...pitches) > highestOf4 ? 6 : Math.min(...pitches) < lowestOf4 ? 5 : 4;

    const [lowest, highest] = reach(BASS_TUNINGS[6]);
    for (const { note, pitch } of notes) {
      const octaves = pitch < lowest ? Math.ceil((lowest - pitch) / 12) : pitch > highest ? -Math.ceil((pitch - highest) / 12) : 0;
      if (octaves !== 0) {
        note.fret += 12 * octaves;
        moved++;
      }
    }

    const tab = new TrackTab(track);
    let strings, fingering;
    for (strings = fewest; strings <= 6; strings++) {
      const tuning = BASS_TUNINGS[strings];
      fingering = tab.isPlayable(tuning) ? await optimizers[DEFAULT_OPTIMIZER](tab.problem(tuning)) : null;
      if (fingering) break;
    }
    if (!fingering) throw new Error(`Can't finger ${track.name} on a bass`);
    tab.apply(BASS_TUNINGS[strings], tab.stringsFor(fingering));
    track.name = 'Bass';
    tunings.push(strings);
  }

  const gp = new alphaTab.exporter.Gp7Exporter().export(score, settings);
  return { gp: Buffer.from(gp).toString('base64'), bars: score.masterBars.length, bassStrings: tunings, moved };
}
