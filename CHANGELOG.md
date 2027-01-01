# Changelog

## Unreleased

- Fixed installed copies: commands now use `~/ULTRANSC`, `ULTRANSC_HOME` or `--root` instead of Python's package folder, and `ultransc-check` no longer needs the test suite.
- Fixed finished, failed and recovered files being replaced by another file with the same name.
- Fixed interrupted model downloads being treated as complete models.
- Non-English languages now use a multilingual model instead of an English-only one.
- Conversion and transcription time limits now grow with the length of the media.
- The exit code is now 1 when any job failed.
- URLs over `MAX_DURATION` are commented out with a reason, and comments in `links.txt` are kept.

## 0.7.0

- Ported the ULTRANSC runtime from Bash modules to a Python package under `ultransc/`.
- Kept shell files as compatibility launchers only.
- Added Python tests with fake `ffmpeg`, `ffprobe`, `whisper-cli`, and `yt-dlp` binaries.
- Hardened URL queue handling with audio-only `yt-dlp` selection, real extension detection, failed URL preservation, and interrupt recovery.
- Made preflight validation opt-in for normal transcription runs.
- Added packaging metadata, CLI entry points, and a GitHub Actions test workflow.

## 0.7.0-beta1

- Split the earlier monolithic Bash script into modular shell components.
- Added queue folders, crash recovery, retries, setup validation, and beta preflight checks.
