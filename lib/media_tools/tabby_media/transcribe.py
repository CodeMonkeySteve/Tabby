"""Transcribes a recording's bass into a tab score, with sync points for the recording.

    tabby-transcribe AUDIO OUT_DIR [--model medium] [--dtype float32] [--device cuda] [--transpose SEMITONES]

The notes are Tabby's bass model's (see bass_model.py), on its Demucs bass stem, voted on by MuScriptor's transcription of the
bass (of every instrument's); the grid is Beat This!'s beats (see beat_grid.py).  Writes OUT_DIR/score.mid (the quantized
notes, with a tempo for each beat), OUT_DIR/score.musicxml (engraved by MuseScore, as tab), and OUT_DIR/result.json: the score's
tempo and meter, and its sync points (AlphaTab flat sync points: each bar's start in the recording).  Progress goes to stdout,
one message per line (the tools' own goes to stderr).
"""

import argparse
import contextlib
import io
import json
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

import mido
import numpy as np
import torch
from beat_this.inference import File2Beats
from muscriptor import TranscriptionModel, transcription_model
from muscriptor.utils import sheets
from muscriptor.utils.midi import ExportOptions

from tabby_media import bass_model, bass_stem, beat_grid

SAMPLE_RATE = 44100
BAR_OFFSET_MARKER = "muscriptor:bar_offset="
# How far above the bass's median pitch a note is taken as another instrument's: an octave and a fifth, beyond which hardly any
# transcribed notes match a tab's
OUTLIER_SEMITONES = 19
# The score's tempo follows the recording's only where it really moves, since its sync points place each bar in the recording
# anyway: bars are marked with the median tempo of the bars around them, and marked again only when that moves far enough
TEMPO_WINDOW = 5      # bars
TEMPO_CHANGE = 3      # BPM


def log(message: str) -> None:
    print(message, file=sys.__stdout__, flush=True)


def decode(audio: Path, wav: Path, channels: int) -> None:
    """libsndfile, which MuScriptor, Demucs and Beat This! read audio with, can't read AAC (e.g. .m4a) or Opus"""
    subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-y", "-i", str(audio), "-ac", str(channels), "-ar", str(SAMPLE_RATE), str(wav)],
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


def notes_in_seconds(midi: mido.MidiFile) -> list[bass_model.Note]:
    """The MIDI's notes in the recording's seconds: their times (following its tempo map) less the offset that puts its bar
    lines on the recording's downbeats"""
    offset, time, sounding, notes = 0.0, 0.0, {}, []
    for message in midi:  # a MidiFile's messages come with their time in seconds
        time += message.time
        if message.type == "marker" and message.text.startswith(BAR_OFFSET_MARKER):
            offset = float(message.text.removeprefix(BAR_OFFSET_MARKER))
        elif message.type == "note_on" and message.velocity > 0:
            sounding[(message.channel, message.note)] = time
        elif message.type in ("note_on", "note_off") and (message.channel, message.note) in sounding:
            notes.append((sounding.pop((message.channel, message.note)), time, message.note))
    return [bass_model.Note(start - offset, end - offset, note) for start, end, note in sorted(notes)]


def muscriptor_bass(wav: Path, args: argparse.Namespace) -> list[bass_model.Note]:
    """MuScriptor's bass notes, which vote on the bass model's"""
    log(f"Loading the MuScriptor {args.model} model on {args.device}")
    model = load_model(args.model, args.device, getattr(torch, args.dtype))
    # every instrument, as restricting it to the bass lets other instruments' notes into the bass
    log("Transcribing every instrument with MuScriptor")
    midi_bytes, _grid = model.transcribe_and_postprocess(audio=wav, detect_tempo="best-effort",
                                                         export=ExportOptions(quantize=True))
    midi = mido.MidiFile(file=io.BytesIO(midi_bytes))
    midi.tracks = [track for track in midi.tracks if not has_notes(track) or is_bass(track)]
    dropped = drop_unlikely_notes(midi.tracks)
    notes = notes_in_seconds(midi)
    log(f"MuScriptor heard {len(notes)} bass notes" + (f" (and {dropped} likely from other instruments)" if dropped else ""))
    return notes


def beat_periods(bars: list[beat_grid.Bar]) -> list[float]:
    """Each beat's length in seconds (the last as long as the one before it)"""
    times = [beat for bar in bars for beat in bar.beats]
    periods = list(np.diff(times))
    return periods + [periods[-1] if periods else 0.5]


def bar_ends(bars: list[beat_grid.Bar]) -> list[float]:
    return [bar.start for bar in bars[1:]] + [bars[-1].beats[-1] + beat_periods(bars)[-1]]


def bar_tempos(bars: list[beat_grid.Bar]) -> list[int]:
    """Each bar's tempo (quarter notes a minute) in the score, steady unless the recording's moves (see TEMPO_WINDOW)"""
    played = [60 * bar.ticks / beat_grid.BEAT_TICKS / (end - bar.start) for bar, end in zip(bars, bar_ends(bars))]
    half = TEMPO_WINDOW // 2
    tempos, marked = [], None
    for index in range(len(played)):
        tempo = statistics.median(played[max(0, index - half):index + half + 1])
        if marked is None or abs(tempo - marked) >= TEMPO_CHANGE:
            marked = round(tempo)
        tempos.append(marked)
    return tempos


def write_midi(bars: list[beat_grid.Bar], tempos: list[int], notes: list[beat_grid.QuantizedNote], path: Path) -> None:
    """The notes on a bass track, with each change of tempo and meter"""
    midi = mido.MidiFile(ticks_per_beat=beat_grid.BEAT_TICKS)
    events = []  # (tick, order, message): note ends before starts at the same tick
    tick, meter, marked = 0, None, None
    for bar, tempo in zip(bars, tempos):
        if (len(bar.beats), bar.denominator) != meter:
            meter = (len(bar.beats), bar.denominator)
            events.append((tick, 0, mido.MetaMessage("time_signature", numerator=meter[0], denominator=meter[1])))
        if tempo != marked:
            marked = tempo
            events.append((tick, 0, mido.MetaMessage("set_tempo", tempo=mido.bpm2tempo(tempo))))
        tick += bar.ticks
    conductor = mido.MidiTrack()
    bass = mido.MidiTrack([mido.MetaMessage("track_name", name="Bass"), mido.Message("program_change", program=33)])
    note_events = [event for note in notes for event in ((note.start, 2, mido.Message("note_on", note=note.pitch, velocity=96)),
                                                        (note.end, 1, mido.Message("note_off", note=note.pitch)))]
    for track, track_events in ((conductor, events), (bass, note_events)):
        last = 0
        for event_tick, _order, message in sorted(track_events, key=lambda event: event[:2]):
            track.append(message.copy(time=event_tick - last))
            last = event_tick
    midi.tracks = [conductor, bass]
    midi.save(path)


def sync_points(bars: list[beat_grid.Bar]) -> list[dict]:
    """Each bar's start in the recording, and the last bar's end"""
    starts = [bar.start for bar in bars] + bar_ends(bars)[-1:]
    return [{"barIndex": index, "barOccurence": 0, "barPosition": 0, "millisecondOffset": round(start * 1000)}
            for index, start in enumerate(starts)]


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
        mono, stereo = Path(tmp, "mono.wav"), Path(tmp, "stereo.wav")
        decode(args.audio, mono, channels=1)
        decode(args.audio, stereo, channels=2)

        muscriptor_notes = muscriptor_bass(mono, args)
        torch.cuda.empty_cache()

        log("Separating the bass")
        stem = bass_stem.separate(stereo, Path(tmp))
        log("Transcribing the bass with the bass model")
        notes, voted = bass_model.transcribe(stem, muscriptor_notes, args.device)
        log(f"Transcribed {len(notes)} notes, {voted} of them kept by MuScriptor's vote")
        if not notes:
            sys.exit("No bass notes heard")

        log("Finding the beat")
        beats, downbeats = File2Beats(checkpoint_path="final0", device=args.device, dbn=False)(str(stereo))

    bars, quantized, _start = beat_grid.quantize(notes, beats, downbeats)
    for note in quantized:
        note.pitch += args.transpose
    if args.transpose:
        log(f"Transposed by {args.transpose:+d} {'semitone' if abs(args.transpose) == 1 else 'semitones'}")
    tempos = bar_tempos(bars)
    changes = sum(1 for tempo, following in zip(tempos, tempos[1:]) if following != tempo)
    log(f"Tempo {statistics.mode(tempos)} BPM" + (f", changing {changes} {'time' if changes == 1 else 'times'}" if changes else ""))
    midi_path = args.out_dir / "score.mid"
    write_midi(bars, tempos, quantized, midi_path)

    log("Engraving the score")
    engrave(midi_path, args.out_dir / "score.musicxml", quantized=True)

    result = {
        "model": args.model,
        "transpose": args.transpose,
        "notes": len(quantized),
        "votedNotes": voted,
        "muscriptorNotes": len(muscriptor_notes),
        "tempo": statistics.mode(tempos),
        "tempoChanges": changes,
        "beatsPerBar": statistics.mode(len(bar.beats) for bar in bars),
        "syncPoints": sync_points(bars),
    }
    (args.out_dir / "result.json").write_text(json.dumps(result))


if __name__ == "__main__":
    main()
