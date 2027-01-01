"""Keep running and transcribe whatever is dropped into queue/incoming."""

from __future__ import annotations

import platform
import subprocess
import time
from pathlib import Path
from typing import Dict, Optional, Set, Tuple

from .core import App, _is_queue_artifact, run_pipeline

INTERVAL_SECONDS = 5

Snapshot = Dict[str, Tuple[int, int]]


def snapshot(incoming: Path) -> Snapshot:
    found: Snapshot = {}
    for path in incoming.iterdir() if incoming.is_dir() else []:
        try:
            if path.is_file() and not _is_queue_artifact(path):
                stat = path.stat()
                found[path.name] = (stat.st_size, stat.st_mtime_ns)
        except FileNotFoundError:
            continue
    return found


def finished_copying(before: Snapshot, now: Snapshot) -> Set[str]:
    """Files that are not empty and did not change since the previous look."""
    return {name for name, state in now.items() if state[0] > 0 and before.get(name) == state}


def notify(message: str) -> None:
    if platform.system() != "Darwin":
        return
    script = ["on run argv", 'display notification (item 1 of argv) with title "ULTRANSC"', "end run"]
    args = ["osascript"] + [part for line in script for part in ("-e", line)] + [message]
    subprocess.run(args, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def watch(
    root: Path, rounds: Optional[int] = None, interval: float = INTERVAL_SECONDS, course: Optional[str] = None
) -> int:
    app = App(root)
    app.init_folders()
    print(f"Watching {app.paths.incoming}. Drop audio or video there. Press Ctrl-C to stop.")
    before: Snapshot = {}
    links_done = ""
    try:
        while rounds is None or rounds > 0:
            now = snapshot(app.paths.incoming)
            ready = finished_copying(before, now)
            links = "\n".join(app.pending_urls())
            # Links that failed stay in the file, so only act when it changes.
            if ready or (links and links != links_done):
                try:
                    failed = run_pipeline(root, preflight=False, only_files=ready, course=course)
                except SystemExit:
                    notify("Stopped watching because of a problem. See the terminal window.")
                    raise
                links_done = "\n".join(app.pending_urls())
                names = ", ".join(sorted(ready)) or "links.txt"
                notify(f"Some jobs failed: {names}" if failed else f"Transcribed {names}")
                now = {}
            before = now
            rounds = None if rounds is None else rounds - 1
            time.sleep(interval)
    except KeyboardInterrupt:
        print("\nStopped watching.")
    return 0
