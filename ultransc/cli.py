from __future__ import annotations

import argparse
import sys
from pathlib import Path

from .commands import COMMANDS
from .core import run_pipeline
from .home import resolve_root
from .vocabulary import courses
from .watch import watch


def main(argv=None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv and argv[0] in COMMANDS:
        return COMMANDS[argv[0]](argv[1:])
    parser = argparse.ArgumentParser(
        prog="ultransc",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        description="Transcribe everything in queue/incoming and queue/links.txt.",
        epilog="commands for finished transcripts:\n"
        "  ultransc search WORDS   find a word or phrase in every lecture\n"
        "  ultransc open           read, search and listen in your browser\n"
        "  ultransc doctor         list transcripts with repeated or missing text",
    )
    parser.add_argument("--watch", action="store_true", help="Keep running and transcribe files as they are added.")
    parser.add_argument(
        "--root",
        type=Path,
        default=None,
        help="Folder for config, queue, models, logs and workspace (default: ULTRANSC_HOME, the repo checkout, or ~/ULTRANSC).",
    )
    parser.add_argument("--course", default=None, help="Use the word list config/vocabulary/COURSE.txt for this run.")
    preflight = parser.add_mutually_exclusive_group()
    preflight.add_argument("--preflight", action="store_true", help="Run preflight checks before processing.")
    preflight.add_argument("--no-preflight", action="store_true", help="Skip preflight even if config enables it.")
    args = parser.parse_args(argv)
    root = args.root or resolve_root()
    if args.course:
        known = courses(root / "config" / "vocabulary")
        if args.course not in known:
            parser.error(f"no word list for {args.course!r}. Found: {', '.join(known) or 'none'}")
    if args.watch:
        return watch(root.expanduser().resolve(), course=args.course)

    preflight_value = None
    if args.preflight:
        preflight_value = True
    elif args.no_preflight:
        preflight_value = False
    options = {"course": args.course} if args.course else {}
    return run_pipeline(root, preflight=preflight_value, **options)
