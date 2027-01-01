# ULTRANSC

Local-first Python transcription pipeline for long lecture batches.

![Searching three sample lectures in the ULTRANSC library](docs/library.png)

## What It Does

ULTRANSC processes local media files and URL jobs from a filesystem queue, converts audio with `ffmpeg`, transcribes with a local Whisper executable, and writes transcript outputs without sending media to a hosted transcription service.

- Transcribes local audio/video files from `queue/incoming/`
- Downloads URL jobs from `queue/links.txt` with audio-first `yt-dlp` defaults
- Uses two-stage audio preprocessing for noisy speech
- Selects a local Whisper model automatically, with safe fallback behavior
- Retries transient `ffmpeg` and `whisper-cli` failures with exponential backoff
- Moves failed inputs into `queue/failed/`
- Preserves failed URL entries for rerun
- Recovers interrupted files from `queue/processing/`
- Produces `transcript.txt`, `transcript.srt`, `transcript.json`, and `segments.json`

## Implementation

The primary implementation is Python under `ultransc/`.

Compatibility shell launchers remain for existing users:

- `ultransc.sh` -> `python3 -m ultransc`
- `check-setup.sh` -> `python3 -m ultransc.check_setup`
- `setup.sh` -> `python3 -m ultransc.setup`
- `ice.sh` -> `python3 -m ultransc.ice`
- `legacy/transcribe.sh` -> `python3 -m ultransc.legacy_transcribe`

No pipeline, setup, validation, test, or helper logic lives in shell scripts.

## Requirements

- Python 3.9+
- `ffmpeg`
- `ffprobe`
- `whisper-cli`, `whisper-cpp`, or `whisper` from whisper.cpp
- Bash only if using the compatibility launchers

macOS:

```bash
brew install ffmpeg whisper-cpp
```

Ubuntu/Debian:

```bash
sudo apt update
sudo apt install -y ffmpeg curl build-essential cmake git
```

If `whisper-cli` is not available from your package manager, ULTRANSC can use a local executable at `bin/whisper-cli`.

## Setup

From a clone of this repository:

```bash
python3 -m ultransc.setup
```

Or install the commands, then run the setup once:

```bash
python3 -m pip install git+https://github.com/uluhansmsk/ULTRANSC
ultransc-setup
ultransc
```

A clone keeps its config, queue, models and transcripts in the repository folder. An installed copy keeps them in `~/ULTRANSC`. Set `ULTRANSC_HOME` or pass `--root` to use another folder.

The setup command creates runtime folders, installs or builds external tools where possible, downloads a default Whisper model when none exists, and runs validation.

For a read-only environment check:

```bash
python3 -m ultransc.check_setup
```

## Quick Start

1. Put media files in `queue/incoming/`.
2. Optionally add URLs to `queue/links.txt`, one per line.
3. Run:

```bash
python3 -m ultransc
```

4. Read outputs in `workspace/`.

Each completed job creates:

```text
workspace/<clean_name>_<timestamp>_<random>/
```

with:

- `source.<extension>`, the audio, linked rather than copied
- `info.json`
- `transcript.txt`
- `transcript.srt`
- `transcript.json`
- `segments.json`

## Search And Listen

```bash
ultransc search "change of variables"
ultransc open
```

`search` prints the lecture, the time and the surrounding text. `open` builds `library/index.html`, a single page that works offline: search every lecture, click a line and hear it. It contains your transcripts, so treat it as private.

From a clone, use `python3 -m ultransc` in place of `ultransc`.

## Watch A Folder

```bash
ultransc --watch
```

Drop audio or video into `queue/incoming/` and it is transcribed once it has finished copying. macOS shows a notification after each batch. Press Ctrl-C to stop.

## Course Vocabulary

Give Whisper the names and terms it keeps getting wrong. Put one per line in a text file named after the course:

```text
config/vocabulary/circuits.txt

Karnaugh map
Tellegen
Thevenin
```

The list is used when the recording's name contains the course name, such as `Circuits 07.m4a`. For recordings with other names, choose it yourself:

```bash
ultransc --course circuits
```

Words in `config/vocabulary/general.txt` are used for every lecture. Whisper has room for about 500 characters, so list the most important terms first.

## Languages

A course file can name its language, so Italian and English lectures can share one batch:

```text
config/vocabulary/algebra.txt

language: it
mappa di Karnaugh
autovalori
```

Every other recording uses the general setting. Set `LANGUAGE=it` in `config/default.conf` for Italian, or any other Whisper language code. Languages other than English use a compressed Whisper Turbo model.

## Repeated Text

Whisper can get stuck repeating one line, or write no words at all. ULTRANSC checks for this after each lecture and retries once. To find older transcripts with the problem:

```bash
ultransc doctor
```

## Queue Layout

- `queue/incoming/`: new local files
- `queue/processing/`: active files
- `queue/done/`: completed source files
- `queue/failed/`: failed inputs
- `queue/links.txt`: pending URL jobs

Runtime queue contents, logs, downloaded tools, models, and transcript workspaces are intentionally ignored by Git.

## Configuration

Edit `config/default.conf` to tune implemented behavior. In a clone, put personal settings in `config/local.conf` instead: it overrides the defaults and Git ignores it.

Important keys:

- `MODEL`
- `AUTO_DOWNLOAD_MODEL`
- `MODEL_BASE_URL`
- `MAX_DURATION`
- `MIN_FREE_DISK_MB`
- `TARGET_LOUDNESS`
- `LANGUAGE`
- `SKIP_SILENCE`
- `CARRY_CONTEXT`
- `THREADS`
- `WHISPER_CMD`
- `PREFER_METAL`
- `FAST_MODE`
- `WHISPER_SPEED_PRESET`
- `WHISPER_ARGS`
- `FFMPEG_THREADS`
- `STAGE2_MAX_DURATION`
- `YTDLP_FORMAT`
- `YTDLP_EXTRA_ARGS`
- `YTDLP_MAX_FILESIZE`
- `ENABLE_CRASH_RECOVERY`
- `AUTO_CLEANUP_TEMP`
- `RUN_PREFLIGHT`
- `MAX_RETRIES`
- `RETRY_BACKOFF_BASE`
- `RETRY_BACKOFF_MULTIPLIER`

The config parser accepts shell-style assignment lines, comments, and quoted values:

```bash
TARGET_LOUDNESS="-18"
WHISPER_ARGS='--prompt "course lecture"'
```

With `MODEL=auto`, English uses an English-only model and every other `LANGUAGE` uses a multilingual one. If no installed model fits, ULTRANSC downloads one: about 1.5 GB for English, 574 MB for other languages.

URL defaults are intentionally conservative:

- `YTDLP_FORMAT=bestaudio` avoids large video fallbacks.
- `YTDLP_EXTRA_ARGS=--extractor-args youtube:skip=dash` works around known DASH parser failures on some environments.
- Failed URLs remain in `queue/links.txt`.
- URLs longer than `MAX_DURATION` are commented out in `queue/links.txt` with the reason.
- `YTDLP_MAX_FILESIZE` can cap accidental large downloads, for example `500M`.

## Reliability

- Single-instance lock prevents concurrent queue mutation.
- Stale locks are detected by PID.
- Interrupted files in `queue/processing/` return to `queue/incoming/`.
- Metadata and partial download artifacts are ignored and cleaned.
- URL queue interruption preserves the current and remaining URLs.
- `ffmpeg` and Whisper stages run through a bounded retry wrapper.
- Transcript sidecars are validated before a job is marked complete.
- Files with the same name are kept side by side, never replaced.
- The exit code is 1 when any job in the batch failed.

## Tests

```bash
python3 tests/run.py
```

The suite compiles the package, runs unit tests, and checks shell wrapper syntax. Tests use temporary roots and fake external binaries so they do not touch production queues or require real media processing. A minimal generated-audio smoke test exercises real `ffmpeg`/`ffprobe` when they are available and skips otherwise.

Preflight is opt-in for normal transcription runs:

```bash
python3 -m ultransc.preflight
ULTRANSC_RUN_PREFLIGHT=1 python3 -m ultransc
```

## Code Structure

- `ultransc/core.py`: pipeline orchestration, queue handling, model selection, audio conversion, Whisper invocation
- `ultransc/transcripts.py`: reading transcripts, repeat detection, search
- `ultransc/library.py`, `ultransc/library.html`: the offline library page
- `ultransc/commands.py`: `search`, `open` and `doctor`
- `ultransc/watch.py`: watch mode
- `ultransc/check_setup.py`: setup validator
- `ultransc/setup.py`: bootstrap/install flow
- `ultransc/ice.py`: transcript snippet helper
- `ultransc/legacy_transcribe.py`: Python version of the old one-shot URL helper
- `tests/`: Python tests and compatibility launcher checks

## iPad App

An early iPad app for recording and on-device transcription lives in [`ios/ULTRANSCWorker`](ios/ULTRANSCWorker/README.md).

## Design Notes

ULTRANSC is intentionally file-queue based instead of service-first. That keeps media local, makes interrupted work inspectable, and allows long lecture batches to be resumed without a database. The tradeoff is that queue directories and runtime logs are operational state, so they are ignored rather than committed.

The Python port keeps external command calls as argument lists instead of shell strings. This makes `ffmpeg`, `yt-dlp`, and Whisper integration easier to test and avoids shell interpolation hazards from filenames, URLs, and user-provided config values.

## Companion Utility

`ice` extracts transcript snippets around matching keywords:

```bash
python3 -m ultransc.ice <lecture-pattern...> -- "keyword1" "keyword2"
```

It scans matching transcripts and saves curated snippets in `blocks/`.

## License

MIT. See `LICENSE`.
