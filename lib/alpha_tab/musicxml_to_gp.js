async (path, title, artist) => {
  // the app's own modules (and the AlphaTab they share), through the importmap resolver registered in AlphaTab's script
  const alphaTab = await nodo.import('@coderline/alphatab');
  const { default: TrackTab, openPitch, MAX_FRET } = await nodo.import('lib/track_tab');
  const { optimizers, DEFAULT_OPTIMIZER } = await nodo.import('lib/fingering');
  const { beatChoices } = await nodo.import('lib/fingering/beam');

  // standard bass tunings by string count: E A D G, B E A D G, and B E A D G C
  const BASS_TUNINGS = { 4: [43, 38, 33, 28], 5: [43, 38, 33, 28, 23], 6: [48, 43, 38, 33, 28, 23] };
  const BASS_PROGRAMS = { first: 32, last: 39 };  // General MIDI's basses
  // the lowest and highest pitches a tuning reaches
  const reach = tuning => [tuning.at(-1), tuning[0] + MAX_FRET];
  // how many notes (or chords) must need a bigger bass, and what share of the track's, before one is used, since some are likely
  // transcription errors
  const MIN_NOTES = 4;
  const MIN_SHARE = 0.05;
  const enough = (count, total) => count >= MIN_NOTES && count >= total * MIN_SHARE;

  const staffNotes = staff => staff.bars.flatMap(bar => bar.voices.flatMap(voice => voice.beats.flatMap(beat => beat.notes)));

  // whether a track's notes (by index, in a fingering problem) can be played together, as the optimizer sees it
  const fit = (problem, notes) => beatChoices(notes.map(i => problem.notes[i])).length > 0;

  // a track's beats whose notes can't be played together in a tuning
  const crowdedBeats = (tab, tuning) => {
    const problem = tab.problem(tuning);
    return tab.beats.filter(beat => !fit(problem, beat.notes));
  };

  // Drops a track's note, with the notes tied, slid or hammered to and from it, so no tie is left dangling; returns how many
  const dropChain = (tab, i) => {
    let count = 0;
    for (const note of tab.chainNotes[tab.chains[i]].map(member => tab.notes[member])) {
      if (!note.beat.notes.includes(note)) continue;
      note.beat.removeNote(note);
      count++;
    }
    return count;
  };

  // Drops the highest notes of the track's beats that can't be played together in a tuning; returns how many were dropped
  const dropCrowdedNotes = (tab, tuning) => {
    const problem = tab.problem(tuning);
    let count = 0;
    for (const beat of crowdedBeats(tab, tuning)) {
      const kept = [];
      for (const i of beat.notes.toSorted((a, b) => tab.original[a].pitch - tab.original[b].pitch)) {
        if (fit(problem, [...kept, i])) {
          kept.push(i);
        } else {
          count += dropChain(tab, i);
        }
      }
    }
    return count;
  };

  const optimize = optimizers[DEFAULT_OPTIMIZER];

  // The first beat of a fingering problem the optimizer can't finger the beats up to, e.g. for a chord played over a tied note
  // whose string it needs
  const failingBeat = async problem => {
    let [lo, hi] = [1, problem.beats.length];
    while (lo < hi) {
      const mid = Math.floor((lo + hi) / 2);
      if (await optimize({ ...problem, beats: problem.beats.slice(0, mid) })) lo = mid + 1;
      else hi = mid;
    }
    return problem.beats[lo - 1];
  };

  // Fingers a track in a tuning, dropping the highest note of each beat the optimizer can't finger; returns how many were dropped
  const fingerTrack = async (track, tuning) => {
    let count = 0;
    for (;;) {
      const tab = new TrackTab(track);
      const problem = tab.problem(tuning);
      const fingering = await optimize(problem);
      if (fingering) {
        tab.apply(tuning, tab.stringsFor(fingering));
        return count;
      }
      const { notes } = await failingBeat(problem);
      count += dropChain(tab, notes.reduce((high, i) => (tab.original[i].pitch > tab.original[high].pitch ? i : high)));
    }
  };

  // Numbers the ties in MusicXML (MuseScore writes none), pairing each stop with the earliest open start of its pitch in its
  // voice, since AlphaTab pairs unnumbered ties by a pitch it has replaced with the string and fret on a tab staff
  const numberTies = xml => {
    let next = 1;
    const open = new Map();  // the open starts' numbers, by voice and pitch
    return xml.replace(/<note[ >][\s\S]*?<\/note>/g, note => {
      if (!note.includes('<tied ')) return note;
      const pitch = /<pitch>([\s\S]*?)<\/pitch>/.exec(note)?.[1].replace(/\s+/g, '');
      const key = `${/<voice>(\d+)<\/voice>/.exec(note)?.[1]}|${pitch}`;
      // a note continuing a tie stops the previous one before starting the next
      const stop = note.replace(/<tied type="stop"\/>/g, tag => {
        const [number, ...others] = open.get(key) ?? [];
        if (number === undefined) return tag;
        open.set(key, others);
        return `<tied type="stop" number="${number}"/>`;
      });
      return stop.replace(/<tied type="start"\/>/g, () => {
        open.set(key, [...(open.get(key) ?? []), next]);
        return `<tied type="start" number="${next++}"/>`;
      });
    });
  };

  const settings = new alphaTab.Settings();
  const xml = numberTies(await fs.promises.readFile(path, 'utf8'));
  const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(new TextEncoder().encode(xml), settings);
  score.title = title;
  score.artist = artist || '';

  // MuseScore writes a bass's tab tuning at its written pitch, an octave above its sounding pitch, which AlphaTab plays
  for (const staff of score.tracks.flatMap(track => track.staves)) {
    if (staff.displayTranspositionPitch === -12) staff.stringTuning.tunings = staff.tuning.map(pitch => pitch - 12);
  }

  // MuseScore engraves a bass on a 5-string, so bass tracks are fingered on the fewest strings that play their notes instead: 4, or
  // 5 for enough notes below the low E, or 6 for enough beyond the G string's top fret, or more for enough chords needing more
  // strings.  Other notes out of reach are moved into it by octaves, and other notes it can't play are dropped.
  const tunings = [];
  let moved = 0;
  let dropped = 0;
  for (const track of score.tracks) {
    const program = track.playbackInfo.program;
    if (program < BASS_PROGRAMS.first || program > BASS_PROGRAMS.last || !TrackTab.isStringed(track)) continue;

    const notes = track.staves.flatMap(staff => staffNotes(staff)
      .map(note => ({ note, pitch: note.fret + openPitch(staff.tuning, note.string) })));
    const [lowestOf4, highestOf4] = reach(BASS_TUNINGS[4]);
    const enoughNotes = test => enough(notes.filter(({ pitch }) => test(pitch)).length, notes.length);
    const fewest = enoughNotes(pitch => pitch > highestOf4) ? 6 : enoughNotes(pitch => pitch < lowestOf4) ? 5 : 4;

    const [lowest, highest] = reach(BASS_TUNINGS[fewest]);
    for (const { note, pitch } of notes) {
      const octaves = pitch < lowest ? Math.ceil((lowest - pitch) / 12) : pitch > highest ? -Math.ceil((pitch - highest) / 12) : 0;
      if (octaves !== 0) {
        note.fret += 12 * octaves;
        moved++;
      }
    }

    let strings = fewest;
    while (strings < 6) {
      const tab = new TrackTab(track);
      if (!enough(crowdedBeats(tab, BASS_TUNINGS[strings]).length, tab.beats.length)) break;
      strings++;
    }
    dropped += dropCrowdedNotes(new TrackTab(track), BASS_TUNINGS[strings]);
    dropped += await fingerTrack(track, BASS_TUNINGS[strings]);
    track.name = 'Bass';
    // MuseScore writes only the tab staff's clef, so AlphaTab would show the bass's notation in treble clef
    for (const bar of track.staves.flatMap(staff => staff.bars)) bar.clef = alphaTab.model.Clef.F4;
    tunings.push(strings);
  }

  const gp = new alphaTab.exporter.Gp7Exporter().export(score, settings);
  return { gp: Buffer.from(gp).toString('base64'), bars: score.masterBars.length, bassStrings: tunings, moved, dropped };
}
