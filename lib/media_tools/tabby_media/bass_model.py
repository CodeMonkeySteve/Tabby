"""Tabby's bass transcription model: onsets and frames per pitch from a bass stem's CQT, trained on the library's Songsterr bass
tracks (see sandbox/transcribe/bassnet.py, which trains it; its features and network must stay as they are there).  Its notes
are voted on with MuScriptor's: confident ones stand alone, weaker ones need MuScriptor to have the same pitch nearby."""

from dataclasses import dataclass
from pathlib import Path

import librosa
import numpy as np
import torch
from torch import nn

WEIGHTS = Path(__file__).parent.parent / "models" / "bassnet.pt"
SAMPLE_RATE = 16000
HOP = 160                       # 10 ms frames
FRAMES_PER_SECOND = SAMPLE_RATE // HOP
LOWEST_PITCH = 21               # A0
PITCHES = 60                    # A0 to G#5
BINS_PER_SEMITONE = 3
BINS = (PITCHES + 12) * BINS_PER_SEMITONE
WINDOW, OVERLAP = 3000, 200     # frames the model sees at once, and those at each window's edges left to the next

CONFIDENT = 0.3                 # onset probability of a note that stands without MuScriptor's vote
AGREED = 0.1                    # onset probability of a note that MuScriptor's vote keeps
SUSTAIN = 0.5                   # frame probability that holds a note
MIN_GAP = 3                     # frames between onsets
NEARBY = 0.06                   # seconds between a note's onset and MuScriptor's for its vote


@dataclass
class Note:
    start: float                # seconds in the recording
    end: float
    pitch: int


class BassNet(nn.Module):
    def __init__(self, channels: int = 32, hidden: int = 256):
        super().__init__()

        def block(inputs: int, outputs: int, kernel: tuple[int, int]) -> nn.Sequential:
            return nn.Sequential(nn.Conv2d(inputs, outputs, kernel, padding=(kernel[0] // 2, kernel[1] // 2)),
                                 nn.BatchNorm2d(outputs), nn.ReLU())

        self.convolutions = nn.Sequential(
            block(1, channels, (3, 3)), block(channels, channels, (3, 3)),
            nn.MaxPool2d((1, BINS_PER_SEMITONE)),
            block(channels, 2 * channels, (3, 3)),
            block(2 * channels, 2 * channels, (1, 25)),  # two octaves: a note's lower harmonics
            nn.Dropout(0.25),
        )
        self.project = nn.Sequential(nn.Linear(2 * channels * (BINS // BINS_PER_SEMITONE), hidden * 2), nn.ReLU(),
                                     nn.Dropout(0.25))
        self.recurrent = nn.GRU(hidden * 2, hidden, batch_first=True, bidirectional=True)
        self.onset = nn.Linear(hidden * 2, PITCHES)
        self.frame = nn.Linear(hidden * 2 + PITCHES, PITCHES)

    def forward(self, cqt: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        """cqt: (batch, frames, bins) in dB → onset and frame logits (batch, frames, pitches)"""
        x = self.convolutions(((cqt + 40) / 40).unsqueeze(1))
        batch, channels, frames, bins = x.shape
        x = self.project(x.permute(0, 2, 1, 3).reshape(batch, frames, channels * bins))
        x, _ = self.recurrent(x)
        onset = self.onset(x)
        return onset, self.frame(torch.cat([x, torch.sigmoid(onset).detach()], dim=-1))


def features(stem: Path) -> np.ndarray:
    """The stem's CQT in dB below its loudest bin, (frames, bins)"""
    audio, _ = librosa.load(stem, sr=SAMPLE_RATE, mono=True)
    cqt = np.abs(librosa.cqt(audio, sr=SAMPLE_RATE, hop_length=HOP, fmin=librosa.midi_to_hz(LOWEST_PITCH), n_bins=BINS,
                             bins_per_octave=12 * BINS_PER_SEMITONE))
    # rounded through float16 as the training features were stored
    return librosa.amplitude_to_db(cqt, ref=np.max).T.astype(np.float16).astype(np.float32)


def predict(stem: Path, device: str) -> tuple[np.ndarray, np.ndarray]:
    """Onset and frame probabilities (frames, pitches) of the stem"""
    model = BassNet().to(device)
    model.load_state_dict(torch.load(WEIGHTS, map_location=device))
    model.eval()
    cqt = features(stem)
    onset = np.zeros((len(cqt), PITCHES), dtype=np.float32)
    frame = np.zeros_like(onset)
    with torch.no_grad():
        for start in range(0, len(cqt), WINDOW - 2 * OVERLAP):
            piece = torch.from_numpy(cqt[start:start + WINDOW]).unsqueeze(0).to(device)
            onset_logits, frame_logits = model(piece)
            keep = 0 if start == 0 else OVERLAP
            end = start + piece.shape[1]
            onset[start + keep:end] = torch.sigmoid(onset_logits[0, keep:]).cpu().numpy()
            frame[start + keep:end] = torch.sigmoid(frame_logits[0, keep:]).cpu().numpy()
            if end >= len(cqt):
                break
    return onset, frame


def decode(onset: np.ndarray, frame: np.ndarray, threshold: float) -> list[tuple[Note, float]]:
    """Notes one at a time, each with its onset probability: one at each peak of the strongest pitch's onset probability, held
    while its frame probability lasts (until the next onset)"""
    strongest = onset.max(axis=1)
    middle = strongest[1:-1]
    peaks = np.flatnonzero((middle >= strongest[:-2]) & (middle > strongest[2:]) & (middle >= threshold)) + 1
    peaks = [peak for i, peak in enumerate(peaks) if not i or peak - peaks[i - 1] >= MIN_GAP]
    notes = []
    for i, peak in enumerate(peaks):
        index = int(onset[peak].argmax())
        following = peaks[i + 1] if i + 1 < len(peaks) else len(frame)
        end = peak + 1
        while end < following and frame[end, index] >= SUSTAIN:
            end += 1
        note = Note(peak / FRAMES_PER_SECOND, max(end, peak + 2) / FRAMES_PER_SECOND, index + LOWEST_PITCH)
        notes.append((note, float(onset[peak, index])))
    return notes


def transcribe(stem: Path, muscriptor_notes: list[Note], device: str) -> tuple[list[Note], int]:
    """The bass model's notes that are confident, or that MuScriptor also has (the same pitch nearby), and how many of them
    MuScriptor's vote kept"""
    onset, frame = predict(stem, device)
    onsets = np.array([note.start for note in muscriptor_notes])
    pitches = np.array([note.pitch for note in muscriptor_notes])
    kept, voted = [], 0
    for note, probability in decode(onset, frame, AGREED):
        if probability >= CONFIDENT:
            kept.append(note)
        elif len(onsets) and ((np.abs(onsets - note.start) <= NEARBY) & (pitches == note.pitch)).any():
            kept.append(note)
            voted += 1
    return kept, voted
