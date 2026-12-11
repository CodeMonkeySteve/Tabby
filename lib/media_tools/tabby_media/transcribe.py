"""Transcribes a recording's bass into a tab score, with sync points for the recording.

    tabby-transcribe AUDIO OUT_DIR [--model medium] [--dtype float32] [--device cuda] [--transpose SEMITONES]

Writes OUT_DIR/score.mid (the quantized transcription), OUT_DIR/score.musicxml (engraved by MuseScore, as tab), and
OUT_DIR/result.json: the score's tempo and meter, and its sync points (AlphaTab flat sync points: each bar's start in the
recording).  Progress goes to stdout, one message per line (MuScriptor's own goes to stderr).
"""

import argparse
import contextlib
import json
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

import mido
import torch
from muscriptor import TranscriptionModel, transcription_model
from muscriptor.utils import sheets
from muscriptor.utils.midi import ExportOptions

SAMPLE_RATE = 44100
BAR_OFFSET_MARKER = "muscriptor:bar_offset="
# How far above the bass's median pitch a note is taken as another instrument's: an octave and a fifth, beyond which hardly any
# transcribed notes match a tab's
OUTLIER_SEMITONES = 19


def log(message: str) -> None:
    print(message, file=sys.__stdout__, flush=True)


def decode(audio: Path, wav: Path) -> None:
    """libsndfile, which MuScriptor reads audio with, can't read AAC (e.g. .m4a) or Opus"""
    subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-y", "-i", str(audio), "-ac", "1", "-ar", str(SAMPLE_RATE), str(wav)],
        check=True,
    )


def load_model(size: str, device: str, dtype: torch.dtype) -> TranscriptionModel:
    # MuScriptor 0.4 loads the weights onto the device too, so the float32 model and its weights are there at once, which is too
    # much for large in 12 GB; loading the weights into memory instead keeps only the model there.  bfloat16 then halves it.
    load_file = transcription_model.load_file
    transcription_model.load_file = lambda path, device=None: load_file(path, device="cpu")
    try:
        return TranscriptionModel.load_model(size, device=device, dtype=dtype)
    finally:
        transcription_model.load_file = load_file


def engrave(midi_path: Path, musicxml_path: Path, quantized: bool) -> None:
    """The transcription as MusicXML, engraved by MuseScore (as MuScriptor's sheet music is) on a tab staff"""
    binary = sheets.find_musescore()
    with tempfile.TemporaryDirectory(prefix="tabby-engrave-") as tmp:
        options = Path(tmp, "import.xml")
        options.write_text(sheets.import_options(quantized))
        mscx = Path(tmp, "score.mscx")
        subprocess.run([binary, "-M", str(options), "-o", str(mscx), str(midi_path)], check=True, capture_output=True)
        sheets.convert_to_tab_staves(mscx)
        subprocess.run([binary, "-o", str(musicxml_path), str(mscx)], check=True, capture_output=True)


def has_notes(track: mido.MidiTrack) -> bool:
    return any(message.type == "note_on" for message in track)


def is_bass(track: mido.MidiTrack) -> bool:
    """General MIDI's basses are programs 32-39"""
    return any(message.type == "program_change" and 32 <= message.program <= 39 for message in track)


def transpose(track: mido.MidiTrack, semitones: int) -> None:
    for message in track:
        if message.type in ("note_on", "note_off"):
            message.note += semitones


def drop_unlikely_notes(tracks: list[mido.MidiTrack]) -> int:
    """Drops the bass notes that are likely other instruments': all but the lowest of the notes starting together (a bass mostly
    plays one at a time, and few transcribed chords match a tab's), and those far above the bass's median pitch; returns how
    many"""
    starts = []  # (track, tick, note) of each note's start
    for index, track in enumerate(tracks):
        tick = 0
        for message in track:
            tick += message.time
            if message.type == "note_on" and message.velocity > 0:
                starts.append((index, tick, message.note))
    if not starts:
        return 0
    ceiling = statistics.median(note for _, _, note in starts) + OUTLIER_SEMITONES
    lowest = {}
    for _, tick, note in starts:
        lowest[tick] = min(note, lowest.get(tick, note))
    dropped = {(index, tick, note) for index, tick, note in starts if note > lowest[tick] or note >= ceiling}

    for index, track in enumerate(tracks):
        kept, tick, last_tick, ending = [], 0, 0, set()  # ending: the dropped notes still sounding, by channel and note
        for message in track:
            tick += message.time
            key = (message.channel, message.note) if message.type in ("note_on", "note_off") else None
            if message.type == "note_on" and message.velocity > 0 and (index, tick, message.note) in dropped:
                ending.add(key)
                continue
            if key in ending and (message.type == "note_off" or message.velocity == 0):
                ending.discard(key)
                continue
            kept.append(message.copy(time=tick - last_tick))
            last_tick = tick
        track[:] = kept
    return len(dropped)


def sync_points(midi: mido.MidiFile) -> list[dict]:
    """Each bar's start in the recording: its time in the MIDI (following its tempo map), less the offset that puts the
    MIDI's bar lines on the recording's downbeats"""
    bar_offset = 0.0
    beats_per_bar = 4
    tempos = []  # (tick, microseconds per beat)
    tick = 0
    for message in mido.merge_tracks(midi.tracks):
        tick += message.time
        if message.type == "marker" and message.text.startswith(BAR_OFFSET_MARKER):
            bar_offset = float(message.text.removeprefix(BAR_OFFSET_MARKER))
        elif message.type == "time_signature" and tick == 0:
            beats_per_bar = message.numerator * 4 // message.denominator
        elif message.type == "set_tempo":
            tempos.append((tick, message.tempo))
    end_tick = tick
    tempos = tempos or [(0, 500000)]

    def seconds_at(target: int) -> float:
        seconds, last_tick, tempo = 0.0, 0, tempos[0][1]
        for change_tick, change_tempo in tempos:
            if change_tick > target:
                break
            seconds += mido.tick2second(change_tick - last_tick, midi.ticks_per_beat, tempo)
            last_tick, tempo = change_tick, change_tempo
        return seconds + mido.tick2second(target - last_tick, midi.ticks_per_beat, tempo)

    bar_ticks = beats_per_bar * midi.ticks_per_beat
    return [
        {"barIndex": bar, "barOccurence": 0, "barPosition": 0,
         "millisecondOffset": round((seconds_at(bar * bar_ticks) - bar_offset) * 1000)}
        for bar in range(end_tick // bar_ticks + 1)
    ]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("audio", type=Path)
    parser.add_argument("out_dir", type=Path)
    parser.add_argument("--model", default="medium", help="MuScriptor model size: small, medium, or large")
    parser.add_argument("--device", default="cuda" if torch.cuda.is_available() else "cpu")
    parser.add_argument("--dtype", default="float32", choices=["bfloat16", "float32"])
    # e.g. for a recording between semitones, whose notes are heard a semitone off the key it's played in
    parser.add_argument("--transpose", type=int, default=0, help="semitones to move the notes by")
    args = parser.parse_args()
    # only progress messages go to stdout, not MuScriptor's own
    with contextlib.redirect_stdout(sys.stderr):
        transcribe(args)


def transcribe(args: argparse.Namespace) -> None:
    args.out_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="tabby-transcribe-") as tmp:
        log("Decoding audio")
        wav = Path(tmp, "audio.wav")
        decode(args.audio, wav)

        log(f"Loading the {args.model} model on {args.device}")
        model = load_model(args.model, args.device, getattr(torch, args.dtype))

        # every instrument, as restricting it to the bass lets other instruments' notes into the bass
        log("Transcribing the bass")
        midi_bytes, grid = model.transcribe_and_postprocess(audio=wav, detect_tempo="best-effort", export=ExportOptions(quantize=True))

    midi_path = args.out_dir / "score.mid"
    midi_path.write_bytes(midi_bytes)
    midi = mido.MidiFile(midi_path)
    midi.tracks = [track for track in midi.tracks if not has_notes(track) or is_bass(track)]
    notes = sum(1 for message in mido.merge_tracks(midi.tracks) if message.type == "note_on" and message.velocity > 0)
    log(f"Transcribed {notes} notes" + (f" at {grid.bpm:.0f} BPM" if grid else ", without finding the beat"))
    if dropped := drop_unlikely_notes(midi.tracks):
        notes -= dropped
        log(f"Dropped {dropped} {'note' if dropped == 1 else 'notes'} likely from other instruments")
    if args.transpose:
        for track in midi.tracks:
            transpose(track, args.transpose)
        log(f"Transposed by {args.transpose:+d} {'semitone' if abs(args.transpose) == 1 else 'semitones'}")
    midi.save(midi_path)

    log("Engraving the score")
    engrave(midi_path, args.out_dir / "score.musicxml", quantized=bool(grid and grid.beat_subdivision))

    result = {
        "model": args.model,
        "transpose": args.transpose,
        "notes": notes,
        "tempo": round(grid.bpm) if grid else None,
        "beatsPerBar": grid.beats_per_bar if grid else None,
        "steadyTempo": grid.steady if grid else None,
        "syncPoints": sync_points(midi) if grid else [],
    }
    (args.out_dir / "result.json").write_text(json.dumps(result))


if __name__ == "__main__":
    main()
