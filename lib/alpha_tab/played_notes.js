async (path, notesPath) => {
  const PERCUSSION_CHANNEL = 9;
  const TICKS_PER_QUARTER = 960;

  // An IMidiFileHandler that keeps the notes and tempo changes the MidiFileGenerator plays
  class NoteCollector {
    notes = [];
    tempos = [];
    tickShift = 0;

    addTickShift(tickShift) { this.tickShift = tickShift; }
    addTempo(tick, tempo) { this.tempos.push({ tick, tempo }); }
    addNote(track, start, length, key, velocity, channel) {
      this.notes.push({ track, start, length, key, velocity, percussion: channel === PERCUSSION_CHANNEL });
    }
    addTimeSignature() {}
    addRest() {}
    addControlChange() {}
    addProgramChange() {}
    addBend() {}
    addNoteBend() {}
    finishTrack() {}
  }

  // Converts MIDI ticks to milliseconds through the tempo changes
  const tempoMap = (tempos) => {
    const segments = [];
    let ms = 0;
    tempos.toSorted((a, b) => a.tick - b.tick).forEach(({ tick, tempo }, index) => {
      if (index > 0) {
        const previous = segments.at(-1);
        ms += ((tick - previous.tick) * 60000) / (previous.tempo * TICKS_PER_QUARTER);
      }
      segments.push({ tick, tempo, ms });
    });
    return (tick) => {
      const segment = segments.findLast((s) => s.tick <= tick) ?? segments[0];
      return segment.ms + ((tick - segment.tick) * 60000) / (segment.tempo * TICKS_PER_QUARTER);
    };
  };

  const settings = new alphaTab.Settings();
  const fileData = await fs.promises.readFile(path);
  const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(fileData), settings);
  const percussionTracks = new Set(score.tracks.filter((track) => track.staves.some((staff) => staff.isPercussion))
    .map((track) => track.index));

  const collector = new NoteCollector();
  const generator = new alphaTab.midi.MidiFileGenerator(score, settings, collector);
  generator.generate();
  const toMs = tempoMap(collector.tempos);

  const notes = collector.notes
    .filter((note) => note.length > 0)
    .map(({ track, start, length, key, velocity, percussion }) => {
      const startMs = toMs(start);
      return {
        track, pitch: key, velocity, start: startMs, duration: toMs(start + length) - startMs,
        percussion: percussion || percussionTracks.has(track),
      };
    })
    .sort((a, b) => a.start - b.start);

  const occurrences = new Map();
  const bars = generator.tickLookup.masterBars.map(({ masterBar, start }) => {
    const occurrence = occurrences.get(masterBar.index) ?? 0;
    occurrences.set(masterBar.index, occurrence + 1);
    return { barIndex: masterBar.index, occurrence, tick: start, ms: toMs(start) };
  });

  await fs.promises.writeFile(notesPath, JSON.stringify({ tickShift: collector.tickShift, notes, bars }));
  return { notes: notes.length, bars: bars.length };
}
