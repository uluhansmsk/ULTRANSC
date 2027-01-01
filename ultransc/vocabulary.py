"""Word lists that help Whisper spell course terms correctly."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import List, Optional

from .transcripts import normalize

GENERAL = "general"
# Whisper accepts about 224 prompt tokens and silently drops the start of longer ones.
MAX_CHARACTERS = 500

TEMPLATE = """# Words Whisper should know, one per line. This list is used for every lecture.
# For one course, add a file next to this one, such as circuits.txt. It is used
# when the recording's name contains "circuits", or with: ultransc --course circuits
"""


@dataclass(frozen=True)
class Vocabulary:
    course: str
    terms: List[str]
    dropped: int

    @property
    def prompt(self) -> str:
        return ", ".join(self.terms) + "." if self.terms else ""


def read_terms(path: Path) -> List[str]:
    if not path.is_file():
        return []
    lines = (line.split("#", 1)[0].strip() for line in path.read_text(encoding="utf-8").splitlines())
    return [" ".join(line.split()) for line in lines if line]


def courses(folder: Path) -> List[str]:
    return sorted(path.stem for path in folder.glob("*.txt") if path.stem != GENERAL) if folder.is_dir() else []


def match_course(names: List[str], recording: str) -> str:
    """Pick the course whose whole name appears in the recording's name, longest first."""
    spoken = f" {normalize(recording.replace('_', ' ').replace('-', ' '))} "
    for name in sorted(names, key=len, reverse=True):
        wanted = normalize(name.replace("_", " ").replace("-", " "))
        if wanted and f" {wanted} " in spoken:
            return name
    return ""


def load_vocabulary(folder: Path, recording: str, course: Optional[str] = None) -> Vocabulary:
    """Combine the course list with the general one. Course terms come first."""
    chosen = course or match_course(courses(folder), recording)
    found = (read_terms(folder / f"{chosen}.txt") if chosen else []) + read_terms(folder / f"{GENERAL}.txt")
    terms: List[str] = []
    seen = set()
    length = dropped = 0
    for term in found:
        if term.casefold() in seen:
            continue
        seen.add(term.casefold())
        if length + len(term) + 2 > MAX_CHARACTERS:
            dropped += 1
            continue
        terms.append(term)
        length += len(term) + 2
    return Vocabulary(chosen, terms, dropped)
