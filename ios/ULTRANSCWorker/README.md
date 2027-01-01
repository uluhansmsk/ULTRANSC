# ULTRANSC for iPad

Record or import lectures on an iPad and transcribe them on the device. The app
uses the same job and result format as the ULTRANSC command line, described in
[`contracts/`](../../contracts/README.md).

- **Fast** uses Apple Speech, in English or Italian.
- **Accurate** uses Whisper Small with voice activity detection, in English only.
- **Academic** uses Apple Dictation with course vocabulary and is experimental.

**Status: early development.** Unit tests and builds pass, but recording through
interruptions, long recordings and navigation still need testing on a physical
iPad. See [the open checks](Documentation/PHASE4_4_1_INCIDENT.md#physical-isolation-matrix).
Keep a second recording of anything important.

## Requirements

- Xcode 26 with the iOS 26 platform component installed.
- An Apple development team selected for the `ULTRANSCWorker` target.
- iPadOS 26 on hardware supported by `SpeechTranscriber`; the primary target is
  the M1 iPad Air 5th generation.
- Network access may be needed once to download the selected locale's system
  Speech model. Transcription itself uses `SpeechTranscriber` on device.

The Whisper framework is not stored in this repository. Build it once before
opening the project (needs CMake, and downloads the whisper.cpp source):

```bash
./Vendor/build-whisper.sh
```

Open `ULTRANSCWorker.xcodeproj`, select the iPad and development team, then run.
The deployment target and device family are iPadOS 26 and iPad only.

## Workflow

1. Tap **Select Audio** and choose an M4A, WAV, or MP3 with the system Files picker.
2. The app gains security-scoped access, hashes the coordinated provider file,
   reuses an identical managed source when present, or copies and verifies a new
   local source, then releases the external URL.
3. Choose English or Italian before importing. The language becomes immutable
   job metadata; runtime support is checked by the selected transcriber.
4. Choose **Fast** (`SpeechTranscriber`) or **Academic**
   (`DictationTranscriber`). Academic starts from `timeIndexedLongDictation`,
   optionally adds `farField` and `atypicalSpeech`, and supplies up to 100
   normalized profile phrases through `AnalysisContext.contextualStrings`.
5. Tap **Transcribe**. The app requests Speech permission, ensures model assets,
   disables display idle sleep, and analyzes the local `AVAudioFile` in one
   foreground session.
6. Only final results are normalized into canonical segments. The progress UI
   says **Finalized audio** because this is the result-range end reported by
   Speech, not a claimed compute percentage.
7. Export the selected run directory with the system document picker.

The exported directory contains `job.json`, authoritative `result.json`,
`transcript.txt`, `transcript.srt`, noncanonical `run.json`, and noncanonical
`engine-output.json`. The latter retains result alternatives when the selected
Apple module reports them. Source audio is omitted.

## Managed storage and run identity

```text
Application Support/ULTRANSC/Jobs/<job-id>/
├── job.json
├── source.<ext>
└── runs/<run-id>/
    ├── job.json
    ├── result.json
    ├── transcript.txt
    ├── transcript.srt
    ├── run.json
    └── engine-output.json
```

Reimporting an already-managed byte-identical source finds it by SHA-256 and
byte count before copying it again. `job_id` remains stable; every attempt gets
a fresh UUIDv7 `run_id`, including failed and cancelled attempts. `run.json` is
versioned experiment metadata but is deliberately outside `ultransc.result` V1.

## Duration and finalization

Imported media duration is loaded asynchronously from an `AVURLAsset` created
with `AVURLAssetPreferPreciseDurationAndTimingKey: true`. This matters for
formats such as VBR MP3 whose default asset duration may be an estimate. Once
the complete `AVAudioFile` has been submitted, both engines call
`finalizeAndFinishThroughEndOfInput()`; no measured duration is passed to Speech
as a stop time. The result duration is the larger of precise container duration
and the final analyzed range, so a metadata underestimate cannot clip canonical
segments.

## Segment cleanup

Apple final result units remain one-to-one canonical segments. After whitespace
and newline normalization, a unit is omitted only when it contains no Unicode
letter or number. Thus `.`, `...`, and `???` are noise; `X`, `3`, `R^n`, `No.`,
and non-ASCII letters remain transcript content. Removed units leave timestamp
gaps intact.

## Custom language model hook

`AppleDictationEngine` accepts an optional prepared
`SFSpeechLanguageModel.Configuration` and adds
`DictationTranscriber.ContentHint.customizedLanguage(modelConfiguration:)`.
Phase 2.5 does not author, compile, or manage custom language models. Academic
mode works without one using the preset, condition hints, and contextual
strings. A later profile compiler can supply the configuration without changing
the engine protocol or canonical result.

## Thermal instrumentation

Each run records start, peak, end, and transitions from
`ProcessInfo.thermalState`, plus Low Power Mode, device identifier, OS,
processing time, duration, and RTF. A critical state is shown prominently and
blocks starting a new run while already critical; it never silently changes
recognition settings.

## Timing normalization

Apple final result ranges are mapped one-to-one to segments. Seconds are rounded
to integer milliseconds using nearest/away-from-zero rounding. Empty normalized
text is ignored. A rounded start that falls before the preceding end is advanced
to that end; if the result then ends before its adjusted start, normalization
fails rather than fabricating a new range. End times are capped at the resolved
duration (precise container duration or, defensively, the later final
analyzed range). Confidence is omitted because the app uses result-level ranges
and does not assign a synthetic segment confidence.

Apple documents finalized result ranges as ordered and non-overlapping, so the
overlap rule is defensive against rounding and malformed output.

## Tests and cross-validation

Run the portable Swift tests:

```bash
cd ios/ULTRANSCWorker
swift test
```

Type-check every app source against the iOS 26 SDK without signing:

```bash
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun swiftc -typecheck -target arm64-apple-ios26.0 -sdk "$SDK" \
  -module-cache-path /tmp/ultransc-swift-module-cache -swift-version 5 \
  $(find ULTRANSCWorker -name '*.swift' -type f | sort)
```

Generate a bundle with the Swift contract implementation and validate it with
the producer-neutral Python validator:

```bash
ios/ULTRANSCWorker/Tools/generate_fixture.sh /tmp/ultransc-swift-bundle
python3 tools/validate_bundle.py /tmp/ultransc-swift-bundle
```

Use the same validator for a bundle exported from the iPad:

```bash
python3 tools/validate_bundle.py "/path/to/<run-id>"
```

The validator parses both JSON files with the Phase 1 Python contract, verifies
job/source identity and transport integrity, and compares Python-rendered TXT
and SRT to the Swift files byte-for-byte. It contains no Apple-specific branch.

## Real-device sequence

Import the poor-quality MA2 lecture once. Run **Fast**, then **Academic** with
far-field and difficult/accented speech enabled and the Mathematical Analysis
profile selected. Confirm two distinct run IDs under one job, validate both
exported run directories with `tools/validate_bundle.py`, and compare processing
time, RTF, thermal peak/transitions, segment count, prose, terminology, spoken
mathematics, and obvious hallucinations. Repeat with a short controlled file
first if the installed model assets changed. Do not attribute any quality or
stability conclusion to Phase 2.5 until this physical-device A/B run completes.

## Phase 3 capture and library

The application opens as an iPad `NavigationSplitView` with Library, Record, and
Settings. `AVAudioRecorder` captures AAC-LC M4A at the activated input route's
actual sample rate, mono, 96 kbps when the preferred encoder configuration is
accepted, and a single minimal AAC fallback otherwise. It checkpoints a noncanonical active-session
marker, observes interruptions and input-route changes, and adopts a finalized
recording through the same `ManagedSourceImporter` used by Files and open-URL
intake. `UIBackgroundModes = audio` is used only for active recording.

The Share Extension target copies one supported audio file into the App Group
`group.com.ultransc.worker`. The main app hashes, deduplicates, inspects, and
adopts it on activation. Configure that App Group for both target identifiers in
the Apple Developer portal before installing on a physical iPad.

## Phase 3.1 physical-device recovery

Files-picker intake now copies into an app-local staging directory before
hashing and records the explicit stages `queued`, `copying`, `hashing`,
`deduplicating`, `inspecting`, `creating_job`, and `ready`. Failures become
`failed`; stale transitional records become `interrupted`; both remain retryable.
Files-picker intake is independent of the Share Extension App Group handoff.

Library rows use direct destination `NavigationLink` values rather than a
separate list-selection route. A source with zero runs is a normal, navigable
source and exposes playback plus a Fast-recommended Transcribe action. Library
enumeration is rebuilt from disk, includes canonical Jobs and visible legacy
Imports/Bundles, and resolves missing display duration from managed audio or a
validated canonical historical result. Unknown duration is never displayed as
zero.

Recorder setup diagnostics identify permission, directory, category, mode,
activation, route inspection, destination validation, settings construction,
`AVAudioRecorder.init`, `prepareToRecord`, and `record`. The session uses
`.playAndRecord` with `.measurement` and `.allowBluetoothHFP`; it does not request
a hard-coded sample rate, channel count, or preferred input.

Managed sources support metadata, saved contexts, multiple runs, native audio
playback, speed and seek controls, transcript search/copy, segment-to-audio
seeking, native file sharing, and explicit run/source deletion. Full results are
loaded only on source detail screens; the library index reads lightweight
`job.json`, `source.json`, and `run.json` metadata.

See `Documentation/PHASE3.md` for storage, recovery, legacy-data, and
`.ultransc` package decisions. Simulator and unsigned device builds:

Phase 3.2 keeps this physically validated recorder as the selected backend. It
adds five-second atomic health/capacity checkpoints, stalled-write detection,
low-storage protection, and visible recovery/raw export for damaged interrupted
artifacts. Determinate progress is clamped before it reaches SwiftUI. A
fragmented `AVAssetWriter` prototype is compiled but deliberately not selectable
until it passes the physical crash and long-recording matrix in
`Documentation/PHASE3_2.md`.

Phase 4.2 preserves the Whisper Small W0 baseline and adds W1–W3 controls for
native `no_context` and verified Silero VAD. Completed Whisper runs receive a
noncanonical repetition-analysis `quality.json`; canonical V1 files are not
changed. See `Documentation/PHASE4_2.md` for the exact matrix, VAD defaults,
model hash, and warning thresholds.

```bash
xcodebuild -project ULTRANSCWorker.xcodeproj -scheme ULTRANSCWorker \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
xcodebuild -project ULTRANSCWorker.xcodeproj -scheme ULTRANSCWorker \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```
