"""The commands that work on finished transcripts: search, open and doctor."""

from __future__ import annotations

import argparse
import webbrowser
from pathlib import Path
from typing import List

from .home import resolve_root
from .library import build_library
from .transcripts import clock, damaged, load_lectures, search


def _parser(name: str, description: str) -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog=f"ultransc {name}", description=description)
    parser.add_argument("--root", type=Path, default=None, help="ULTRANSC folder (default: see ultransc --help).")
    return parser


def _root(args: argparse.Namespace) -> Path:
    return (args.root or resolve_root()).expanduser().resolve()


def search_command(argv: List[str]) -> int:
    parser = _parser("search", "Find a word or phrase in every transcript.")
    parser.add_argument("words", nargs="+", help="Word or phrase. Case, accents and punctuation are ignored.")
    parser.add_argument("--in", dest="title", default="", help="Only search lectures whose title contains this.")
    parser.add_argument("--limit", type=int, default=20, help="Most results to show (default: 20).")
    args = parser.parse_args(argv)
    lectures = [item for item in load_lectures(_root(args)) if args.title.casefold() in item.title.casefold()]
    hits = search(lectures, " ".join(args.words))
    for hit in hits[: max(args.limit, 0)]:
        print(f"{hit.lecture.title}  {clock(hit.lecture.lines[hit.line].start_ms)}\n    {hit.snippet}\n")
    if not hits:
        print(f"Nothing found in {len(lectures)} lecture(s).")
        return 1
    found_in = len({str(hit.lecture.folder) for hit in hits})
    more = f" Showing {args.limit}; use --limit for more." if len(hits) > args.limit else ""
    print(f"{len(hits)} result(s) in {found_in} lecture(s).{more} 'ultransc open' lets you listen to them.")
    return 0


def open_command(argv: List[str]) -> int:
    parser = _parser("open", "Open all lectures in your browser, with search and click-to-play audio.")
    parser.add_argument("--no-browser", action="store_true", help="Only write the page.")
    args = parser.parse_args(argv)
    lectures = load_lectures(_root(args))
    page = build_library(_root(args), lectures)
    with_audio = sum(lecture.audio is not None for lecture in lectures)
    print(f"{len(lectures)} lecture(s), {with_audio} with audio: {page}")
    if not args.no_browser:
        webbrowser.open(page.as_uri())
    return 0


def doctor_command(argv: List[str]) -> int:
    args = _parser("doctor", "List transcripts where Whisper got stuck or wrote no words.").parse_args(argv)
    lectures = load_lectures(_root(args))
    found = damaged(lectures)
    if not found:
        print(f"All {len(lectures)} transcript(s) look fine.")
        return 0
    print(f"{len(found)} of {len(lectures)} transcripts have repeated or missing text:\n")
    for lecture, share in found:
        print(f"{share:4.0%}  {lecture.title}  ({clock(lecture.repeated_ms)} of {clock(lecture.length_ms)})")
        print(f"      {f'audio: {lecture.audio}' if lecture.audio else 'no audio saved'}")
    print("\nTo redo one, copy its audio into queue/incoming and run ultransc.")
    print("If the lecture was not in English, set LANGUAGE in config/default.conf first.")
    return 1


COMMANDS = {"search": search_command, "open": open_command, "doctor": doctor_command}
