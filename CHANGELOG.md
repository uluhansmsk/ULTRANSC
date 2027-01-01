# Changelog

## Unreleased

- Added course word lists in `config/vocabulary/`, chosen by the recording's name or with `--course`.
- A course list can set its language with a line such as `language: it`, so one batch can mix languages.
- Added `config/local.conf` for personal settings that Git ignores.
- Languages other than English now use a compressed Whisper Turbo model, a 574 MB download instead of 1.5 GB. An already installed multilingual model is still used.
- Fixed `--prompt` in `WHISPER_ARGS` being ignored in 0.8.0. Prompts now also apply to the whole recording instead of only its beginning.

## 0.8.0

### New

- `ultransc search` finds a word or phrase in every transcript, ignoring case, accents and line breaks.
- `ultransc open` builds one offline page with all lectures, search and click-to-play audio.
- `ultransc doctor` lists transcripts with repeated or missing text.
- `ultransc --watch` transcribes files as they are dropped into `queue/incoming`, with a notification on macOS.
- Progress with the time left. Full Whisper output now goes to `logs/whisper.log`.
- An early iPad app for recording and on-device transcription, and the job and result format it shares with the command line.

### Changed

- Whisper no longer carries earlier text forward by default, which was the main cause of endless repeats. Set `CARRY_CONTEXT=true` for the old behavior.
- A repetitive transcript is retried once with careful settings and silence skipping, and the better result is kept. The first retry downloads a 0.9 MB voice detection model.
- A recording without any speech now fails with a clear message instead of producing an empty transcript.
- Job folders now hold the audio as `source.<extension>`, linked instead of copied, in place of `raw_input`.
- yt-dlp is downloaded only when `links.txt` contains a URL.

### Fixed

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
