"""Finds a recording's sync points from its score: aligns the score's notes (AlphaTab#write_played_notes) to the recording.

    tabby-sync AUDIO NOTES OUT

Writes OUT (JSON): each played bar's time in the recording, as AlphaTab flat sync points, and the runs of bars whose sync is
doubtful.  Progress goes to stdout, one message per line.  See sandbox/auto-sync for how it was developed and evaluated.
"""

import argparse
import contextlib
import io
import json
import subprocess
from pathlib import Path

import librosa
import numpy as np
import pandas as pd
from synctoolbox.dtw.mrmsdtw import sync_via_mrmsdtw
from synctoolbox.dtw.utils import compute_optimal_chroma_shift, make_path_strictly_monotonic, shift_chroma_vectors
from synctoolbox.feature.chroma import pitch_to_chroma, quantize_chroma, quantized_chroma_to_CENS
from synctoolbox.feature.csv_tools import df_to_pitch_features, df_to_pitch_onset_features
from synctoolbox.feature.dlnco import pitch_onset_features_to_DLNCO
from synctoolbox.feature.pitch import audio_to_pitch_features
from synctoolbox.feature.pitch_onset import audio_to_pitch_onset_features
from scipy.ndimage import median_filter
from synctoolbox.feature.utils import estimate_tuning

SAMPLE_RATE = 22050
FEATURE_RATE = 50
MIDI_MIN, MIDI_MAX = 21, 108
SILENCE_DB = -40
SILENCE_WINDOW_S = 0.05
ONSET_HOP = 256
ONSET_LATENCY_MS = 15  # librosa's onset strength peaks this long after an attack
TEMPO_WINDOW_BARS = 9
MAX_LOCAL_TEMPO_CHANGE = 0.12  # against the neighboring bars' median
VITERBI_REACH_MS = 250
PATH_PRIOR_MS = 80  # how far a bar's onsets may pull it from the DTW path, as a Gaussian's standard deviation
EDGE_ANCHOR = 0.2  # the share of the bars at each end that the song's middle starts after
EDGE_BARS = 16  # the bars whose tempo is extrapolated to the ends
EDGE_TOLERANCE_MS = 3000  # how far the alignment's ends may be from that extrapolation, at least
EDGE_TOLERANCE = 0.25  # and relative to the extrapolated time
EDGE_MARGIN_MS = 3000  # of audio kept beyond the extrapolated ends
SYNCED_BARS = 4  # the run of bars with a steady tempo that marks the first and last bars in sync
SYNCED_TEMPO_SPREAD = 0.1  # how far the run's bars' tempos may stray from the run's median
SYNCED_TEMPO_RANGE = 0.25  # and the run's from the song's middle
TEMPO_WEIGHT = 300.0
PROBLEM_TEMPO_RANGE = 0.25  # a bar's tempo against the score, compared with the song's middle
PROBLEM_TEMPO_SPREAD = 0.15  # and with its neighbors
PROBLEM_MATCH = 0.25  # the onset strength below which a bar's notes don't line up with the recording
PROBLEM_MATCH_BARS = 2  # in a run of at least this many bars  # cost of a bar's length straying from the local tempo, per squared log ratio, against onset strength


def load_audio(path):
    pcm = subprocess.run(['ffmpeg', '-v', 'error', '-i', str(path), '-ac', '1', '-ar', str(SAMPLE_RATE), '-f', 'f32le', '-'],
                         capture_output=True, check=True).stdout
    return np.frombuffer(pcm, dtype=np.float32).astype(np.float64)


def sounding_range(audio):
    """The first and last sample above the silence threshold, relative to the loudest window."""
    window = int(SILENCE_WINDOW_S * SAMPLE_RATE)
    frames = len(audio) // window
    rms = np.sqrt(np.mean(audio[:frames * window].reshape(frames, window) ** 2, axis=1))
    db = 20 * np.log10(np.maximum(rms, 1e-10) / rms.max())
    loud = np.flatnonzero(db > SILENCE_DB)
    return loud[0] * window, (loud[-1] + 1) * window


def notes_frame(notes, offset_ms):
    df = pd.DataFrame(notes)
    df = df[(df.pitch >= MIDI_MIN) & (df.pitch <= MIDI_MAX)].copy()
    df['start'] = (df.start - offset_ms) / 1000
    df['duration'] = df.duration / 1000
    df['instrument'] = np.where(df.percussion, 'percussive', 'pitched')
    return df.reset_index(drop=True)


def score_features(df):
    f_pitch = df_to_pitch_features(df, feature_rate=FEATURE_RATE)
    f_peaks = df_to_pitch_onset_features(df)
    return pitch_to_chroma(f_pitch=f_pitch), f_peaks, f_pitch.shape[1]


def audio_features(audio, tuning):
    f_pitch = audio_to_pitch_features(f_audio=audio, Fs=SAMPLE_RATE, tuning_offset=tuning, feature_rate=FEATURE_RATE)
    f_peaks = audio_to_pitch_onset_features(f_audio=audio, Fs=SAMPLE_RATE, tuning_offset=tuning)
    return pitch_to_chroma(f_pitch=f_pitch), f_peaks, f_pitch.shape[1]


def onset_envelope(audio):
    envelope = librosa.onset.onset_strength(y=audio.astype(np.float32), sr=SAMPLE_RATE, hop_length=ONSET_HOP)
    return (envelope - envelope.mean()) / envelope.std()


def implausible_bars(score_ms, audio_ms):
    """Flags displaced bars: those whose tempo against the score speeds up on one side and slows down on the other, beyond the
    neighboring bars' variation.  A lasting step in that tempo is a tempo the score has wrong, not an error."""
    ratios = np.log(np.diff(audio_ms) / np.diff(score_ms))
    known = ~np.isnan(ratios)
    deviations = ratios - median_filter(np.where(known, ratios, np.nanmedian(ratios)), size=TEMPO_WINDOW_BARS, mode='nearest')
    off_tempo = np.abs(deviations) > np.log1p(MAX_LOCAL_TEMPO_CHANGE)
    displaced = np.zeros(len(audio_ms), dtype=bool)
    displaced[1:-1] = off_tempo[:-1] & off_tempo[1:] & (np.sign(deviations[:-1]) != np.sign(deviations[1:]))
    displaced[:-1] |= ~known
    displaced[1:] |= ~known
    return displaced | np.isnan(audio_ms)


def repair(score_ms, audio_ms, flagged):
    """Interpolates flagged bars between their reliable neighbors, or extrapolates them at the nearest reliable tempo."""
    reliable = np.flatnonzero(~flagged)
    if reliable.size < 2:
        return audio_ms
    repaired = np.interp(score_ms, score_ms[reliable], audio_ms[reliable])
    edge = TEMPO_WINDOW_BARS
    for indices, anchors in ((np.arange(reliable[0]), reliable[:edge]), (np.arange(reliable[-1] + 1, len(score_ms)), reliable[-edge:])):
        if indices.size:
            ratio = np.median(np.diff(audio_ms[anchors]) / np.diff(score_ms[anchors]))
            anchor = anchors[0] if indices[0] < anchors[0] else anchors[-1]
            repaired[indices] = audio_ms[anchor] + (score_ms[indices] - score_ms[anchor]) * ratio
    return repaired


def note_strengths(bar_starts, bar_ends, note_starts, to_audio_ms, envelope, offsets):
    """For each bar, the mean onset strength of its notes' mapped onsets at each frame offset (zero for bars without notes)."""
    frame_ms = ONSET_HOP / SAMPLE_RATE * 1000
    strengths = np.zeros((len(bar_starts), len(offsets)))
    for i, (start, end) in enumerate(zip(bar_starts, bar_ends)):
        frames = np.round((to_audio_ms(note_starts[(note_starts >= start) & (note_starts < end)]) + ONSET_LATENCY_MS) / frame_ms)
        frames = frames[~np.isnan(frames)].astype(int)
        frames = frames[(frames + offsets[0] >= 0) & (frames + offsets[-1] < len(envelope))]
        if frames.size:
            strengths[i] = envelope[frames[:, None] + offsets[None, :]].mean(axis=0)
    return strengths


def viterbi_bars(score_ms, base_ms, note_starts, to_audio_ms, envelope):
    """Bar times near the base times that best line the bars' notes up with the audio's onsets while keeping a steady tempo."""
    frame_ms = ONSET_HOP / SAMPLE_RATE * 1000
    offsets = np.arange(-round(VITERBI_REACH_MS / frame_ms), round(VITERBI_REACH_MS / frame_ms) + 1)
    strengths = note_strengths(score_ms, np.append(score_ms[1:], np.inf), note_starts,
                               lambda ms: to_audio_ms(ms) + (base_ms[np.searchsorted(score_ms, ms, side='right') - 1]
                                                             - to_audio_ms(score_ms[np.searchsorted(score_ms, ms, side='right') - 1])),
                               envelope, offsets)
    ratios = np.diff(base_ms) / np.diff(score_ms)
    expected = median_filter(ratios, size=TEMPO_WINDOW_BARS, mode='nearest') * np.diff(score_ms)

    candidates = base_ms[:, None] + offsets[None, :] * frame_ms
    match = strengths
    strengths = strengths - 0.5 * (offsets * frame_ms / PATH_PRIOR_MS) ** 2
    cost = -strengths[0]
    back = []
    for i in range(1, len(base_ms)):
        intervals = candidates[i][None, :] - candidates[i - 1][:, None]
        with np.errstate(invalid='ignore', divide='ignore'):
            transition = TEMPO_WEIGHT * np.log(np.maximum(intervals, 1e-3) / expected[i - 1]) ** 2
        total = cost[:, None] + transition
        back.append(np.argmin(total, axis=0))
        cost = total[back[-1], np.arange(len(offsets))] - strengths[i]
    chosen = [int(np.argmin(cost))]
    for pointers in reversed(back):
        chosen.append(int(pointers[chosen[-1]]))
    chosen.reverse()
    rows = np.arange(len(base_ms))
    has_notes = np.any(match != 0, axis=1)
    return candidates[rows, chosen], np.where(has_notes, match[rows, chosen], np.nan)


def expected_span_ms(score_ms, audio_ms, score_start_ms, score_end_ms):
    """Where the score's first and last notes should fall in the audio at the tempo of the bars near each end of the song's
    middle, or None for an end the alignment already matches within the tolerance."""
    count = len(score_ms)
    span = []
    for anchor, window, edge_ms in ((int(count * EDGE_ANCHOR), slice(int(count * EDGE_ANCHOR), int(count * EDGE_ANCHOR) + EDGE_BARS),
                                     score_start_ms),
                                    (int(count * (1 - EDGE_ANCHOR)), slice(int(count * (1 - EDGE_ANCHOR)) - EDGE_BARS,
                                                                            int(count * (1 - EDGE_ANCHOR))), score_end_ms)):
        ratio = np.nanmedian(np.diff(audio_ms[window]) / np.diff(score_ms[window]))
        expected = audio_ms[anchor] + (edge_ms - score_ms[anchor]) * ratio
        aligned = np.interp(edge_ms, score_ms, audio_ms)
        tolerance = max(EDGE_TOLERANCE_MS, abs(edge_ms - score_ms[anchor]) * ratio * EDGE_TOLERANCE)
        span.append(expected if abs(aligned - expected) > tolerance else None)
    return span


def extrapolate_edges(score_ms, audio_ms):
    """Places the bars before the first steady run of bars and after the last at that run's tempo, since an intro or outro
    with samples, ambience or spoken words aligns poorly.  Returns the bar times and which were extrapolated."""
    ratios = np.log(np.diff(audio_ms) / np.diff(score_ms))
    count = len(ratios)
    middle = np.nanmedian(ratios[int(count * 0.2):int(count * 0.8)]) if count >= 5 else np.nanmedian(ratios)

    def steady(start):
        window = ratios[start:start + SYNCED_BARS]
        if len(window) < SYNCED_BARS or np.any(np.isnan(window)):
            return None
        median = np.median(window)
        spread_ok = np.all(np.abs(window - median) < np.log1p(SYNCED_TEMPO_SPREAD))
        range_ok = abs(median - middle) < np.log1p(SYNCED_TEMPO_RANGE)
        return np.exp(median) if spread_ok and range_ok else None

    times = audio_ms.copy()
    extrapolated = np.zeros(len(audio_ms), dtype=bool)
    first = next(((i, tempo) for i in range(count) if (tempo := steady(i))), None)
    last = next(((i, tempo) for i in reversed(range(count)) if (tempo := steady(i))), None)
    if first:
        anchor, tempo = first
        times[:anchor] = audio_ms[anchor] - (score_ms[anchor] - score_ms[:anchor]) * tempo
        extrapolated[:anchor] = True
    if last:
        start, tempo = last
        anchor = start + SYNCED_BARS
        times[anchor + 1:] = audio_ms[anchor] + (score_ms[anchor + 1:] - score_ms[anchor]) * tempo
        extrapolated[anchor + 1:] = True
    return times, extrapolated


def bar_label(bar):
    return f"{bar['barIndex'] + 1}" + (f" (play {bar['occurrence'] + 1})" if bar['occurrence'] else '')


def problem_bars(bars, score_ms, audio_ms, extrapolated, matches):
    """Runs of bars whose sync is doubtful, each with the reason: the score may not match the recording there."""
    ratios = np.diff(audio_ms) / np.diff(score_ms)
    ratios = np.append(ratios, ratios[-1])
    logs = np.log(ratios)
    middle = np.nanmedian(logs[int(len(logs) * 0.2):int(len(logs) * 0.8)])
    local = median_filter(np.nan_to_num(logs, nan=middle), size=TEMPO_WINDOW_BARS, mode='nearest')
    off_tempo = (np.abs(logs - middle) > np.log1p(PROBLEM_TEMPO_RANGE)) | (np.abs(logs - local) > np.log1p(PROBLEM_TEMPO_SPREAD))
    weak = np.nan_to_num(matches, nan=np.inf) < PROBLEM_MATCH
    runs = np.convolve(weak, np.ones(PROBLEM_MATCH_BARS), mode='full')
    weak_run = np.array([any(runs[i:i + PROBLEM_MATCH_BARS] >= PROBLEM_MATCH_BARS) for i in range(len(weak))]) & weak

    def reason(i):
        if extrapolated[i]:
            return 'extrapolated', "Intro or outro placed at the tempo of the nearest synced bars"
        if off_tempo[i]:
            return 'tempo', ("Played at {:.2f}x the score's tempo, against {:.2f}x elsewhere: the score may have extra or missing "
                             "bars, or a wrong time signature or tempo").format(ratios[i], np.exp(middle))
        if weak_run[i]:
            return 'match', "The score's notes don't line up with the recording"
        return None

    problems = []
    for i, bar in enumerate(bars):
        found = reason(i)
        if not found:
            continue
        kind, message = found
        if problems and problems[-1]['kind'] == kind and problems[-1]['lastIndex'] == i - 1:
            problems[-1].update(last=bar_label(bar), lastIndex=i)
            if kind == 'tempo':
                problems[-1]['ratios'].append(ratios[i])
                problems[-1]['message'] = ("Played at {:.2f}x the score's tempo, against {:.2f}x elsewhere: the score may have "
                                           "extra or missing bars, or a wrong time signature or tempo").format(
                                               np.median(problems[-1]['ratios']), np.exp(middle))
        else:
            problems.append({'kind': kind, 'first': bar_label(bar), 'last': bar_label(bar), 'lastIndex': i, 'message': message,
                             'ratios': [ratios[i]]})
    return [{'kind': p['kind'], 'bars': p['first'] if p['first'] == p['last'] else f"{p['first']}-{p['last']}",
             'message': p['message']} for p in problems]


def mrmsdtw(score_chroma, score_dlnco, audio_chroma, audio_dlnco):
    path = sync_via_mrmsdtw(f_chroma1=score_chroma, f_onset1=score_dlnco, f_chroma2=audio_chroma, f_onset2=audio_dlnco,
                            input_feature_rate=FEATURE_RATE, verbose=False)
    return make_path_strictly_monotonic(path)


def align(audio_path, score):
    audio = load_audio(audio_path)
    start_sample, end_sample = sounding_range(audio)
    audio_offset_ms = start_sample / SAMPLE_RATE * 1000
    envelope = onset_envelope(audio)
    audio = audio[start_sample:end_sample]

    df = notes_frame(score['notes'], 0)
    score_offset_ms = df.start.min() * 1000
    df['start'] -= df.start.min()

    tuning = estimate_tuning(audio, SAMPLE_RATE)
    score_chroma, score_peaks, score_length = score_features(df)
    audio_chroma, audio_peaks, audio_length = audio_features(audio, tuning)
    score_dlnco = pitch_onset_features_to_DLNCO(f_peaks=score_peaks, feature_rate=FEATURE_RATE, feature_sequence_length=score_length)
    audio_dlnco = pitch_onset_features_to_DLNCO(f_peaks=audio_peaks, feature_rate=FEATURE_RATE, feature_sequence_length=audio_length)

    score_chroma_q = quantize_chroma(score_chroma)
    audio_chroma_q = quantize_chroma(audio_chroma)
    shift = compute_optimal_chroma_shift(quantized_chroma_to_CENS(score_chroma_q, 201, 50, FEATURE_RATE)[0],
                                         quantized_chroma_to_CENS(audio_chroma_q, 201, 50, FEATURE_RATE)[0])
    audio_chroma_q = shift_chroma_vectors(audio_chroma_q, shift)
    audio_dlnco = shift_chroma_vectors(audio_dlnco, shift)

    path = mrmsdtw(score_chroma_q, score_dlnco, audio_chroma_q, audio_dlnco)
    bar_score_ms = np.array([bar['ms'] for bar in score['bars']], dtype=float)
    to_frames = lambda ms: (ms - score_offset_ms) / 1000 * FEATURE_RATE
    path_bar_ms = np.interp(to_frames(bar_score_ms), path[0], path[1]) / FEATURE_RATE * 1000
    score_end_ms = score_offset_ms + score_length / FEATURE_RATE * 1000
    expected_start, expected_end = expected_span_ms(bar_score_ms, path_bar_ms, score_offset_ms, score_end_ms)
    if expected_start is not None or expected_end is not None:
        to_frame = lambda ms: round(ms / 1000 * FEATURE_RATE)
        span_start = max(0, to_frame(expected_start - EDGE_MARGIN_MS)) if expected_start is not None else 0
        span_end = min(audio_length, to_frame(expected_end + EDGE_MARGIN_MS)) if expected_end is not None else audio_length
        audio_chroma_q = audio_chroma_q[:, span_start:span_end]
        audio_dlnco = audio_dlnco[:, span_start:span_end]
        audio_offset_ms += span_start / FEATURE_RATE * 1000
        path = mrmsdtw(score_chroma_q, score_dlnco, audio_chroma_q, audio_dlnco)

    score_ms = path[0] / FEATURE_RATE * 1000 + score_offset_ms
    audio_ms = path[1] / FEATURE_RATE * 1000 + audio_offset_ms
    to_audio_ms = lambda ms: np.interp(ms, score_ms, audio_ms, left=np.nan, right=np.nan)

    note_starts = np.unique([note['start'] for note in score['notes']])
    bar_score_ms = np.array([bar['ms'] for bar in score['bars']], dtype=float)
    path_bar_ms = to_audio_ms(bar_score_ms)
    base_ms = repair(bar_score_ms, path_bar_ms, implausible_bars(bar_score_ms, path_bar_ms))
    refined_ms, matches = viterbi_bars(bar_score_ms, base_ms, note_starts, to_audio_ms, envelope)
    repaired_ms, extrapolated = extrapolate_edges(bar_score_ms, refined_ms)
    flagged = implausible_bars(bar_score_ms, refined_ms) | extrapolated
    problems = problem_bars(score['bars'], bar_score_ms, repaired_ms, extrapolated, matches)
    finite = lambda ms: None if np.isnan(ms) else float(ms)
    bars = [{**bar, 'pathMs': finite(to_audio_ms(bar['ms'])), 'refinedMs': finite(refined), 'audioMs': finite(repaired),
             'repaired': bool(flag), 'match': finite(match)}
            for bar, refined, repaired, flag, match in zip(score['bars'], refined_ms, repaired_ms, flagged, matches)]
    return {'tuning': int(tuning), 'chromaShift': int(shift), 'audioStartMs': start_sample / SAMPLE_RATE * 1000,
            'audioEndMs': end_sample / SAMPLE_RATE * 1000, 'alignedStartMs': audio_offset_ms,
            'alignedEndMs': audio_offset_ms + audio_chroma_q.shape[1] / FEATURE_RATE * 1000, 'problems': problems, 'bars': bars}


def sync_points(bars: list[dict]) -> list[dict]:
    """The bars the recording plays, as AlphaTab flat sync points"""
    return [{'barIndex': bar['barIndex'], 'barOccurence': bar['occurrence'], 'barPosition': 0,
             'millisecondOffset': round(bar['audioMs'])}
            for bar in bars if bar['audioMs'] is not None and bar['audioMs'] >= 0]


def log(message: str) -> None:
    print(message, flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('audio', type=Path)
    parser.add_argument('notes', type=Path)
    parser.add_argument('out', type=Path)
    args = parser.parse_args()
    score = json.loads(args.notes.read_text())

    log(f"Aligning {len(score['bars'])} bars to the recording")
    with contextlib.redirect_stdout(io.StringIO()):  # synctoolbox prints progress dots
        result = align(args.audio, score)
    points = sync_points(result['bars'])
    log(f"Synced {len(points)} bars" + (f", {len(result['problems'])} runs of them doubtful" if result['problems'] else ""))
    args.out.write_text(json.dumps({'syncPoints': points, 'problems': result['problems'], 'tuning': result['tuning'],
                                    'chromaShift': result['chromaShift']}))


if __name__ == '__main__':
    main()
