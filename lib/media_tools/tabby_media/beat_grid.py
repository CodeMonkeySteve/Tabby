"""Quantizes transcribed notes onto a beat grid from Beat This!'s beats and downbeats: bars from the downbeats, each beat divided
in straight 16ths or 8th-note triplets (whichever fits its onsets, preferring to keep the previous beat's), and each note's start
and end snapped to the grid.  Times become ticks (960 a quarter).  Bars of 6, 9 or 12 fast beats are compound meters (6/8, 9/8,
12/8): their beats are 8ths, divided in 16ths.  Keep it in step with sandbox/transcribe/quantize.py, which evaluates it."""

from dataclasses import dataclass

import numpy as np

BEAT_TICKS = 960         # a quarter
EIGHTH_TICKS = 480
DIVISIONS = (4, 3)        # straight 16ths, 8th-note triplets
COMPOUND_METERS = (6, 9, 12)
COMPOUND_MAX_PERIOD = 0.4  # seconds; beats of a compound meter's bars faster than this are 8ths
TRIPLET_PENALTY = 0.1     # cost (in beats of onset error) of dividing a beat in triplets
SWITCH_PENALTY = 0.03     # cost of a beat dividing differently than the one before
MISSED_DOWNBEAT = 1.0     # cost of a bar starting on a beat not tracked as a downbeat, or not starting on one that is
SHORT_BAR = 2.5           # cost of a bar shorter than the main meter


@dataclass
class Bar:
    start: float          # seconds
    beats: list           # beat times (seconds)
    divisions: list       # each beat's division (4 or 3, or 2 for an 8th's 16ths)
    beat_ticks: int = BEAT_TICKS

    @property
    def ticks(self):
        return len(self.beats) * self.beat_ticks

    @property
    def denominator(self):
        return 8 if self.beat_ticks == EIGHTH_TICKS else 4

    @property
    def group_ticks(self):
        """The ticks beamed together, which notes shouldn't cross unless they start on a group: a beat, or a compound meter's
        dotted quarter"""
        return 3 * EIGHTH_TICKS if self.beat_ticks == EIGHTH_TICKS else BEAT_TICKS


@dataclass
class QuantizedNote:
    start: int            # ticks from the first bar's start
    end: int
    pitch: int


def steady_bar_starts(downbeat_flags, meter):
    """The beats starting bars: by a Viterbi pass over each beat's position in its bar, stepping through the main meter (or
    restarting early, at a cost), and paying where a bar's start and the tracked downbeats disagree"""
    count = len(downbeat_flags)
    INF = float("inf")
    cost = np.full(meter, INF)
    cost[0] = 0.0
    back = np.zeros((count, meter), dtype=int)
    for i in range(count):
        if i:
            stepped = np.full(meter, INF)
            stepped[1:] = cost[:-1]
            stepped[0] = cost[-1]
            back[i] = (np.arange(meter) - 1) % meter
            restart = cost[:-1].min() + SHORT_BAR if meter > 1 else INF
            if restart < stepped[0]:
                stepped[0] = restart
                back[i, 0] = int(cost[:-1].argmin())
            cost = stepped
        emission = np.zeros(meter)
        emission[0] = 0.0 if downbeat_flags[i] else MISSED_DOWNBEAT
        emission[1:] = MISSED_DOWNBEAT if downbeat_flags[i] else 0.0
        cost = cost + emission
    position = int(cost.argmin())
    positions = []
    for i in range(count - 1, -1, -1):
        positions.append(position)
        position = back[i, position]
    positions.reverse()
    return [i for i, position in enumerate(positions) if position == 0]


def beat_grid(beats, downbeats, first_time, last_time):
    """The beats, extended at the median beat length to whole bars of the main meter from before the first note to after the
    last, the index of each bar's first beat, and the main meter (beats a bar)"""
    beats = np.asarray(beats, dtype=float)
    period = float(np.median(np.diff(beats)))
    tracked = sorted({int(np.argmin(np.abs(beats - downbeat))) for downbeat in downbeats})
    meter = int(np.bincount(np.diff(tracked)).argmax()) if len(tracked) > 1 else 4
    flags = np.zeros(len(beats), dtype=bool)
    flags[tracked] = True
    starts = steady_bar_starts(flags, meter)
    if starts and starts[0] == 0 and not flags[0] and len(starts) > 1:  # the first beat starts a bar only for the pass's sake
        starts = starts[1:]
    first = starts[0] if starts else 0

    bars_before = int(np.ceil(max(0.0, beats[first] - first_time + period / 4) / (meter * period)))
    prepend = max(0, bars_before * meter - first)
    beats = np.concatenate([beats[0] - period * np.arange(prepend, 0, -1), beats])
    first += prepend
    head = first - bars_before * meter
    beats = beats[head:]
    starts = [start + prepend - head for start in starts]
    starts = [first - head - meter * k for k in range(bars_before, 0, -1)] + starts

    while beats[-1] < last_time + period:
        beats = np.append(beats, beats[-1] + period)
    while starts[-1] + meter < len(beats):
        starts.append(starts[-1] + meter)
    return beats, starts, meter


def choose_divisions(beats, onsets):
    """Each beat's division, by a Viterbi pass over the beats: onset error to the nearest grid line, plus penalties"""
    costs = np.zeros((len(beats) - 1, len(DIVISIONS)))
    for i, (start, end) in enumerate(zip(beats[:-1], beats[1:])):
        length = end - start
        inside = onsets[(onsets >= start - length / 8) & (onsets < end - length / 8)]
        for d, division in enumerate(DIVISIONS):
            grid = start + length * np.arange(division + 1) / division
            error = np.abs(inside[:, None] - grid[None, :]).min(axis=1).sum() / length if inside.size else 0.0
            costs[i, d] = error + (TRIPLET_PENALTY if division == 3 and inside.size else 0.0)

    total = costs[0].copy()
    back = np.zeros(costs.shape, dtype=int)
    switch = SWITCH_PENALTY * (1 - np.eye(len(DIVISIONS)))
    for i in range(1, len(costs)):
        options = total[:, None] + switch
        back[i] = options.argmin(axis=0)
        total = options.min(axis=0) + costs[i]
    path = [int(total.argmin())]
    for i in range(len(costs) - 1, 0, -1):
        path.append(int(back[i][path[-1]]))
    return [DIVISIONS[d] for d in reversed(path)]


def grid_offset(beats, onsets, division):
    """How far the onsets sit after the beat grid's lines (seconds), the circular mean of their phases within its divisions:
    a beat tracker can mark beats a little early or late of the bass's attacks, which would snap them to the wrong line"""
    index = np.clip(np.searchsorted(beats, onsets) - 1, 0, len(beats) - 2)
    lengths = beats[index + 1] - beats[index]
    phases = (onsets - beats[index]) / lengths * division % 1
    phase = np.angle(np.mean(np.exp(2j * np.pi * phases))) / (2 * np.pi)
    return phase * float(np.median(lengths)) / division


def grid_slots(beats, divisions, beat_ticks):
    """Every grid line's (time, tick)"""
    times, ticks = [], []
    for i, (start, end, division) in enumerate(zip(beats[:-1], beats[1:], divisions)):
        for k in range(division):
            times.append(start + (end - start) * k / division)
            ticks.append(i * beat_ticks + k * beat_ticks // division)
    times.append(beats[-1])
    ticks.append((len(beats) - 1) * beat_ticks)
    return np.array(times), np.array(ticks)


def quantize(notes, beats, downbeats):
    """(bars, quantized notes, the time of tick 0)"""
    if not notes:
        return [], [], 0.0
    onsets = np.array([note.start for note in notes])
    beats, bar_starts, meter = beat_grid(beats, downbeats, onsets.min(), max(note.end for note in notes))
    compound = meter in COMPOUND_METERS and float(np.median(np.diff(beats))) < COMPOUND_MAX_PERIOD
    beat_ticks = EIGHTH_TICKS if compound else BEAT_TICKS
    beats = beats + grid_offset(beats, onsets, 2 if compound else 4)
    divisions = [2] * (len(beats) - 1) if compound else choose_divisions(beats, onsets)
    slot_times, slot_ticks = grid_slots(beats, divisions, beat_ticks)

    nearest = lambda time: int(np.clip(np.searchsorted(slot_times, time), 1, len(slot_times) - 1))
    def slot(time):
        i = nearest(time)
        return i - 1 if time - slot_times[i - 1] < slot_times[i] - time else i

    quantized, taken = [], set()
    for note in notes:
        start = slot(note.start)
        if start in taken:  # two onsets snapped together: the second moves to the next line, if it's nearly as close
            following = start + 1
            spacing = slot_times[following] - slot_times[start] if following < len(slot_times) else 0
            if spacing and abs(slot_times[following] - note.start) < 0.75 * spacing:
                start = following
            else:
                continue
        taken.add(start)
        end = max(slot(note.end), start + 1)
        quantized.append(QuantizedNote(int(slot_ticks[start]), int(slot_ticks[min(end, len(slot_ticks) - 1)]), int(note.pitch)))
    quantized.sort(key=lambda note: note.start)
    for note, following in zip(quantized, quantized[1:]):
        note.end = min(note.end, following.start)

    bars = []
    for i, start in enumerate(bar_starts):
        end = bar_starts[i + 1] if i + 1 < len(bar_starts) else min(start + meter, len(beats) - 1)
        if end > start:
            bars.append(Bar(float(beats[start]), [float(beat) for beat in beats[start:end]], divisions[start:end], beat_ticks))
    origin = bars[0].start
    offset = bar_starts[0] * beat_ticks
    for note in quantized:
        note.start -= offset
        note.end -= offset
    return bars, [note for note in quantized if note.start >= 0], origin


def tick_times(bars, ticks):
    """The audio times (seconds) of ticks, interpolating between the bars' beats"""
    last = bars[-1].beats
    end = last[-1] + (last[-1] - last[-2] if len(last) > 1 else 0.5)
    beat_times = np.array([beat for bar in bars for beat in bar.beats] + [end])
    return np.interp(np.asarray(ticks, dtype=float) / bars[0].beat_ticks, np.arange(len(beat_times)), beat_times)
