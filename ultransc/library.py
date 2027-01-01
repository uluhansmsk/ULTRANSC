"""Build one offline page with every transcript, search and click-to-play audio."""

from __future__ import annotations

import json
import os
from pathlib import Path
from typing import List, Optional
from urllib.parse import quote

from .transcripts import Lecture, audio_extension, load_lectures

TEMPLATE = Path(__file__).resolve().parent / "library.html"


def _link_audio(lecture: Lecture, folder: Path, number: int) -> Optional[str]:
    """Link the audio next to the page under a name with a real extension."""
    if lecture.audio is None:
        return None
    extension = audio_extension(lecture.audio)
    if not extension:
        return None
    link = folder / f"{number}{extension}"
    try:
        link.symlink_to(os.path.relpath(lecture.audio, folder))
    except OSError:
        return lecture.audio.resolve().as_uri()
    return f"audio/{quote(link.name)}"


def _entry(lecture: Lecture, audio: Optional[str]) -> dict:
    return {
        "title": lecture.title,
        "date": lecture.date,
        "length": lecture.length_ms,
        "audio": audio,
        "hidden": lecture.repeated_ms,
        "lines": [[lecture.lines[i].start_ms, lecture.lines[i].text] for i in lecture.readable_lines()],
    }


def build_library(root: Path, lectures: Optional[List[Lecture]] = None) -> Path:
    lectures = load_lectures(root) if lectures is None else lectures
    audio_folder = root / "library" / "audio"
    audio_folder.mkdir(parents=True, exist_ok=True)
    for old in audio_folder.iterdir():
        if old.is_symlink():
            old.unlink()
    entries = [_entry(lecture, _link_audio(lecture, audio_folder, i)) for i, lecture in enumerate(lectures, 1)]
    # "<" must not appear raw inside the page's script element.
    data = json.dumps(entries, ensure_ascii=False, separators=(",", ":")).replace("<", "\\u003c")
    page = root / "library" / "index.html"
    page.write_text(TEMPLATE.read_text(encoding="utf-8").replace("/*LECTURES*/[]", data, 1), encoding="utf-8")
    return page
