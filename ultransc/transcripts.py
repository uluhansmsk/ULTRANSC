"""Read finished transcripts, find repeated text in them, and search them."""

from __future__ import annotations

import json
import re
import subprocess
import unicodedata
from bisect import bisect_right
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Iterator, List, Optional, Tuple

MIN_REPEATS = 4
LONGEST_PATTERN = 3
JOB_SUFFIX = re.compile(r"_(\d{8}_\d{6})(?:_\d+)?$")
SOUND_MARKER = re.compile(r"^[\[(].*[\])]$")


@dataclass(frozen=True)
class Line:
    start_ms: int
    end_ms: int
    text: str


@dataclass(frozen=True)
class Loop:
    """Lines first..last (inclusive) repeat the pattern that starts at first."""

    first: int
    last: int
    pattern: int


@dataclass
class Lecture:
    folder: Path
    title: str
    date: str
    language: str
    lines: List[Line]
    audio: Optional[Path]
    loops: List[Loop] = field(default_factory=list)

    @property
    def length_ms(self) -> int:
        return self.lines[-1].end_ms if self.lines else 0

    @property
    def repeated_ms(self) -> int:
        return repeated_ms(self.lines, self.loops)

    @property
    def repeated_share(self) -> float:
        return self.repeated_ms / self.length_ms if self.length_ms else 0.0

    def readable_lines(self) -> List[int]:
        """Line numbers worth showing: not the repeats in a loop, nor lines without words."""
        hidden = {i for loop in self.loops for i in range(loop.first + loop.pattern, loop.last + 1)}
        return [i for i, line in enumerate(self.lines) if i not in hidden and normalize(line.text)]


@dataclass(frozen=True)
class Hit:
    lecture: Lecture
    line: int
    snippet: str


def normalize(text: str) -> str:
    """Ignore case, accents, punctuation and spacing when comparing text."""
    plain = "".join(c for c in unicodedata.normalize("NFKD", text.casefold()) if not unicodedata.combining(c))
    return " ".join(re.sub(r"[^\w\s]", " ", plain).split())


def has_words(text: str) -> bool:
    """True when at least one line is speech rather than a marker like [BLANK_AUDIO]."""
    return any(normalize(line) and not SOUND_MARKER.match(line.strip()) for line in text.splitlines())


def read_lines(transcript_json: Path) -> List[Line]:
    """Read whisper.cpp JSON. Raises ValueError when the file is not usable."""
    data = json.loads(transcript_json.read_text(encoding="utf-8", errors="replace"))
    entries = data.get("transcription") if isinstance(data, dict) else None
    if not isinstance(entries, list):
        raise ValueError(f"No transcription in {transcript_json}")
    try:
        return [
            Line(int(entry["offsets"]["from"]), int(entry["offsets"]["to"]), entry["text"].strip())
            for entry in entries
            if entry["text"].strip()
        ]
    except (KeyError, TypeError, AttributeError) as exc:
        raise ValueError(f"Unexpected transcript format in {transcript_json}") from exc


def find_loops(lines: List[Line]) -> List[Loop]:
    """Find places where Whisper got stuck repeating one to three lines."""
    # A silent lecture can come out as hundreds of "." lines, so those count too.
    keys = ["" if SOUND_MARKER.match(line.text) else normalize(line.text) or line.text for line in lines]
    loops: List[Loop] = []
    start = 0
    while start < len(keys):
        found = None
        for pattern in range(1, LONGEST_PATTERN + 1):
            if not all(keys[start : start + pattern]):
                break
            end = start + pattern
            while end < len(keys) and keys[end] == keys[end - pattern]:
                end += 1
            if end - start >= pattern * MIN_REPEATS:
                found = Loop(start, end - 1, pattern)
                break
        if found:
            loops.append(found)
            start = found.last + 1
        else:
            start += 1
    return loops


def repeated_ms(lines: List[Line], loops: List[Loop]) -> int:
    return sum(lines[loop.last].end_ms - lines[loop.first + loop.pattern - 1].end_ms for loop in loops)


def audio_extension(path: Path) -> str:
    """Return the real audio extension, looking inside files that have none."""
    if path.suffix:
        return path.suffix.lower()
    with path.open("rb") as handle:
        head = handle.read(12)
    if head[4:8] == b"ftyp":
        return ".m4a"
    for magic, extension in (
        (b"RIFF", ".wav"),
        (b"ID3", ".mp3"),
        (b"\xff\xfb", ".mp3"),
        (b"\x1aE\xdf\xa3", ".webm"),
        (b"OggS", ".ogg"),
        (b"fLaC", ".flac"),
    ):
        if head.startswith(magic):
            return extension
    return ""


def _duration_ms(path: Path) -> int:
    try:
        result = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        return int(float(result.stdout.strip()) * 1000)
    except (OSError, ValueError):
        return 0


def _find_audio(folder: Path, name: str, length_ms: int, done: Path) -> Optional[Path]:
    for path in sorted(folder.glob("source.*")):
        return path
    if (folder / "raw_input").is_file():
        return folder / "raw_input"
    # Older jobs kept no audio. Accept a finished file with the same name only
    # if it is long enough to be the recording this transcript came from.
    for path in sorted(done.iterdir()) if done.is_dir() else []:
        if path.is_file() and path.stem.replace(" ", "_") == name and _duration_ms(path) + 5000 >= length_ms:
            return path
    return None


def load_lectures(root: Path) -> List[Lecture]:
    """Load every readable transcript, newest first."""
    lectures = []
    workspace = root / "workspace"
    for folder in sorted(workspace.iterdir()) if workspace.is_dir() else []:
        transcript = folder / "transcript.json"
        if not transcript.is_file():
            continue
        try:
            lines = read_lines(transcript)
        except (OSError, ValueError):
            continue
        info = {}
        try:
            info = json.loads((folder / "info.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            pass
        match = JOB_SUFFIX.search(folder.name)
        name = folder.name[: match.start()] if match else folder.name
        try:
            date = datetime.strptime(match.group(1), "%Y%m%d_%H%M%S").strftime("%Y-%m-%d %H:%M") if match else ""
        except ValueError:
            date = ""
        length = lines[-1].end_ms if lines else 0
        lectures.append(
            Lecture(
                folder=folder,
                title=info.get("title") or name.replace("_", " "),
                date=date,
                language=info.get("language", ""),
                lines=lines,
                audio=_find_audio(folder, name, length, root / "queue" / "done"),
                loops=find_loops(lines),
            )
        )
    return sorted(lectures, key=lambda lecture: lecture.date, reverse=True)


def _matches(lecture: Lecture, query: str) -> Iterator[int]:
    shown = lecture.readable_lines()
    starts: List[int] = []
    numbers: List[int] = []
    parts: List[str] = []
    position = 0
    for number in shown:
        text = normalize(lecture.lines[number].text)
        if text:
            starts.append(position)
            numbers.append(number)
            parts.append(text)
            position += len(text) + 1
    joined = " ".join(parts)
    last = -1
    at = joined.find(query)
    while at != -1:
        number = numbers[bisect_right(starts, at) - 1]
        if number != last:
            yield number
            last = number
        at = joined.find(query, at + 1)


def search(lectures: List[Lecture], query: str) -> List[Hit]:
    """Find a word or phrase, including phrases that run across two lines."""
    wanted = normalize(query)
    hits = []
    for lecture in lectures if wanted else []:
        for number in _matches(lecture, wanted):
            nearby = lecture.lines[max(0, number - 1) : number + 2]
            hits.append(Hit(lecture, number, " ".join(line.text for line in nearby)))
    return hits


def clock(milliseconds: int) -> str:
    minutes, seconds = divmod(milliseconds // 1000, 60)
    hours, minutes = divmod(minutes, 60)
    return f"{hours}:{minutes:02d}:{seconds:02d}"


def damaged(lectures: List[Lecture]) -> List[Tuple[Lecture, float]]:
    """Lectures with a noticeable amount of repeated text, worst first."""
    found = [(lecture, lecture.repeated_share) for lecture in lectures if lecture.repeated_share >= 0.01]
    return sorted(found, key=lambda item: item[1], reverse=True)
