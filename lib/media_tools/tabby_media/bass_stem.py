"""Separates a recording's bass stem with Demucs v4 (htdemucs_ft, through audio-separator), which the bass model was trained on"""

import contextlib
import logging
import os
from pathlib import Path

MODEL = "htdemucs_ft.yaml"
# where the image keeps the model, downloaded when it's built (audio-separator downloads it there when first run otherwise)
MODEL_DIR = Path(os.environ.get("TABBY_SEPARATOR_MODELS", Path(__file__).parent.parent / ".separator"))


def separate(audio: Path, out_dir: Path) -> Path:
    """The bass stem of the recording, as a FLAC file in out_dir"""
    from audio_separator.separator import Separator

    separator = Separator(log_level=logging.WARNING, model_file_dir=str(MODEL_DIR), output_dir=str(out_dir),
                          output_format="FLAC", output_single_stem="Bass")
    separator.load_model(model_filename=MODEL)
    with contextlib.redirect_stdout(None):
        separator.separate(str(audio), {"Bass": "bass"})
    return out_dir / "bass.flac"


if __name__ == "__main__":
    # downloads the model (as the image's build does)
    from audio_separator.separator import Separator

    Separator(log_level=logging.WARNING, model_file_dir=str(MODEL_DIR)).load_model(model_filename=MODEL)
