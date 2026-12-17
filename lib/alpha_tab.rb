# frozen_string_literal: true

# Nodo.debug = true
Nodo.modules_root = "#{__dir__}/alpha_tab/node_modules"
class AlphaTab < Nodo::Core
  require alphaTab: '@coderline/alphatab'
  require :fs

  # lets functions import the app's JavaScript modules (app/javascript/lib) by their importmap names
  script <<~JS
    require('node:module').register(require('node:url').pathToFileURL(#{"#{__dir__}/alpha_tab/resolve.mjs".to_json}).href);
  JS

  function :score_info, <<~JS
    async (path) => {
      const settings = new alphaTab.Settings();

      const fileData = await fs.promises.readFile(path);
      const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(fileData), settings);

      // see https://alphatab.net/docs/reference/types
      const scoreInfo = { path: path, tracks: [], hasBackingTrack: !!score.backingTrack?.rawAudioFile };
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

  # Converts a transcription's MusicXML (engraved by MuseScore, see lib/media_tools) into a Guitar Pro 7 file with its bass tracks
  # fingered on the fewest strings that play their notes, returning it (base64), its bar count, each bass track's string count,
  # and how many notes were moved by octaves into reach or dropped from chords; see lib/alpha_tab/musicxml_to_gp.js
  function :musicxml_to_gp, File.read("#{__dir__}/alpha_tab/musicxml_to_gp.js"), timeout: 120

  # Writes a score's notes and played bars in playback order (repeats expanded), timed in milliseconds at the score's own tempo,
  # as JSON to notesPath, for auto-sync (see lib/media_tools/tabby_media/sync.py)
  function :write_played_notes, File.read("#{__dir__}/alpha_tab/played_notes.js")

  # Converts Songsterr page metadata and track JSON into a Guitar Pro 7 file; see lib/alpha_tab/songsterr_to_gp.js
  function :songsterr_to_gp, File.read("#{__dir__}/alpha_tab/songsterr_to_gp.js"), timeout: 120
end
