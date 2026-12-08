# frozen_string_literal: true

# Nodo.debug = true
Nodo.modules_root = "#{__dir__}/alpha_tab/node_modules"
class AlphaTab < Nodo::Core
  require alphaTab: '@coderline/alphatab'
  require :fs

  function :score_info, <<~JS
    async (path) => {
      const settings = new alphaTab.Settings();

      const fileData = await fs.promises.readFile(path);
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(fileData), settings);

      // see https://alphatab.net/docs/reference/types
      const scoreInfo = { path: path, tracks: [] };
      ['album', 'artist', 'copyright', 'instructions', 'music', 'notices', 'subTitle', 'tab', 'tempo', 'title', 'words'].forEach(scoreKey => {
        const value = score[scoreKey];
        if ((value !== undefined) && (value !== null) && (value !== "")) {
          scoreInfo[scoreKey] = value;
        }
      })
      score.tracks.forEach(track => {
        const trackInfo = {};
        ['playbackInfo', 'name', 'isVisibleOnMultiTrack', 'shortName', 'lineBreaks'].forEach(trackKey => {
          const value = track[trackKey];
          if ((value !== undefined) && (value !== null) && (value !== "")) {
            trackInfo[trackKey] = value;
          }
        })
        trackInfo.isPercussion = track.staves.some(staff => staff.isPercussion);
        trackInfo.stringCount = track.staves[0]?.tuning?.length || 0;
        scoreInfo.tracks[track.index] = trackInfo;
      })

      return scoreInfo;
    }
  JS

  # Writes a Guitar Pro 8 score's embedded backing track audio to audioPath, returning its flat sync points, or null if it has none
  function :extract_backing_track, <<~JS
    async (path, audioPath) => {
      const fileData = await fs.promises.readFile(path);
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(fileData), new alphaTab.Settings());
      const audio = score.backingTrack?.rawAudioFile;
      if (!audio) return null;

      await fs.promises.writeFile(audioPath, audio);
      return { syncPoints: score.exportFlatSyncPoints() };
    }
  JS

  # Converts a transcription's MusicXML (engraved by MuseScore, see lib/media_tools) into a Guitar Pro 7 file, returning it
  # (base64) and its bar count
  function :musicxml_to_gp, <<~JS
    async (path, title, artist) => {
      const settings = new alphaTab.Settings();
      const fileData = await fs.promises.readFile(path);
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(fileData), settings);
      score.title = title;
      score.artist = artist || '';
      for (const track of score.tracks) {
        for (const staff of track.staves) {
          // MuseScore writes a bass's tab tuning at its written pitch, an octave above its sounding pitch, which AlphaTab plays
          if (staff.displayTranspositionPitch === -12) {
            staff.stringTuning.tunings = staff.tuning.map(pitch => pitch - 12);
          }
        }
      }
      const gp = new alphaTab.exporter.Gp7Exporter().export(score, settings);
      return { gp: Buffer.from(gp).toString('base64'), bars: score.masterBars.length };
    }
  JS

  # Writes a score's notes and played bars in playback order (repeats expanded), timed in milliseconds at the score's own tempo,
  # as JSON to notesPath, for auto-sync (see lib/media_tools/tabby_media/sync.py)
  function :write_played_notes, File.read("#{__dir__}/alpha_tab/played_notes.js")

  # Converts Songsterr page metadata and track JSON into a Guitar Pro 7 file; see lib/alpha_tab/songsterr_to_gp.js
  function :songsterr_to_gp, File.read("#{__dir__}/alpha_tab/songsterr_to_gp.js"), timeout: 120
end
