# Phase 4.3 — Product transcription presets

ULTRANSC exposes three stable product presets. The canonical job/result V1
contracts are unchanged; preset and engine reproducibility data live in
noncanonical `run.json`.

## Presets

- `fast`: Apple Speech (`SpeechTranscriber`). Recommended and the initial default.
- `accurate`: whisper.cpp `small.en`, Metal/GPU, Flash Attention enabled,
  rolling context disabled (`no_context = true`), verified Silero VAD enabled
  with upstream defaults, timestamps enabled, and translation disabled.
- `academic`: Apple Dictation (`DictationTranscriber`). Experimental.

`accurate` is an immutable alias for the physically validated W3 configuration.
Engine Lab controls configure only runs explicitly launched as experimental and
cannot alter this preset or the saved product default.

Accurate preflight requires both the exact Whisper Small and Silero VAD model
files to pass size and SHA-256 verification. Missing models open setup rather
than creating a failed run.

## Historical runs

New runs record `configuration.preset_id`. Historical Whisper Small runs whose
saved configuration exactly matches W3 are displayed as Accurate without
rewriting their metadata. Other historical Whisper configurations remain
experimental.

## Quality analysis

Transcript-quality sidecars are version 2. A phrase count alone never triggers
a repetition warning. The detector requires substantial global transcript
coverage, a dense local burst, or an extended identical/near-identical segment
run. Version 1 sidecars are reanalyzed lazily from canonical segments.

## Navigation

Top-level Library, Record, and Settings selection recreates the detail
navigation stack. A sidebar selection therefore takes effect even from nested
source and transcript destinations. Library search remains in `SceneStorage`.
