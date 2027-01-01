"""Install ULTRANSC into a clean virtualenv and run it from an unrelated folder.

Needs ffmpeg and network access for the build backend. Whisper, yt-dlp and the
model are stand-ins, so this checks the installation and not transcription quality.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

FAKE_WHISPER = """#!/usr/bin/env bash
while [ $# -gt 0 ]; do
    if [ "$1" = "--output-file" ]; then
        for ext in txt json srt; do echo speech > "$2.$ext"; done
        exit 0
    fi
    shift
done
"""


def main() -> int:
    repo = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="ultransc-install-") as tmp_name:
        tmp = Path(tmp_name)
        source = tmp / "source"
        source.mkdir()
        for name in ("pyproject.toml", "README.md", "LICENSE"):
            shutil.copy2(repo / name, source / name)
        shutil.copytree(repo / "ultransc", source / "ultransc", ignore=shutil.ignore_patterns("__pycache__"))
        subprocess.run([sys.executable, "-m", "venv", str(tmp / "venv")], check=True)
        bin_dir = tmp / "venv" / "bin"
        subprocess.run([str(bin_dir / "python"), "-m", "pip", "install", "-q", str(source)], check=True)

        user_home, cwd = tmp / "home", tmp / "elsewhere"
        user_home.mkdir()
        cwd.mkdir()
        root = user_home / "ULTRANSC"
        env = {key: value for key, value in os.environ.items() if key not in ("ULTRANSC_HOME", "PYTHONPATH")}
        env["HOME"] = str(user_home)

        def run(command: str, *args: str) -> subprocess.CompletedProcess:
            result = subprocess.run(
                [str(bin_dir / command), *args], cwd=cwd, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT
            )
            assert "Traceback" not in result.stdout, result.stdout
            return result

        before = run("ultransc-check")
        assert before.returncode == 1 and "ultransc-setup" in before.stdout, before.stdout

        for rel in ("bin", "models", "queue/incoming"):
            (root / rel).mkdir(parents=True)
        for name, body in (("whisper-cli", FAKE_WHISPER), ("yt-dlp", "#!/bin/sh\nexit 1\n")):
            (root / "bin" / name).write_text(body, encoding="utf-8")
            (root / "bin" / name).chmod(0o755)
        (root / "models" / "ggml-small.en.bin").write_text("model", encoding="utf-8")
        subprocess.run(
            ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=duration=1", str(root / "queue/incoming/talk.wav")],
            check=True,
        )
        done = run("ultransc")
        assert done.returncode == 0, done.stdout
        assert (root / "queue/done/talk.wav").is_file(), done.stdout
        assert list((root / "workspace").glob("talk_*/transcript.txt")), done.stdout
        assert (root / "config/default.conf").is_file()
        opened = run("ultransc", "open", "--no-browser")
        assert opened.returncode == 0 and (root / "library/index.html").is_file(), opened.stdout
        after = run("ultransc-check")
        assert after.returncode == 0, after.stdout
        assert not list(cwd.iterdir()), "nothing should be written to the current folder"
    print("[PASS] clean install works")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
