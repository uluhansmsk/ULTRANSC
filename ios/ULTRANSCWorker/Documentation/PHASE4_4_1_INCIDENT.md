# Phase 4.4.1 Physical Regression Incident Recovery

Date: 2026-10-07  
Checkpoint branch: `checkpoint/phase-4.4-post-audit-regression`  
Checkpoint commit: `c09538968e22c6b190b458e7b1aced0213c96aca`  
Recovery branch: `incident/phase-4.4.1-recovery`

This incident pass stops feature development and restores the Phase 4 product
configuration. It does not begin Phase 5, Medium Whisper, Core ML model setup,
or additional optimization.

## Crash evidence

No ULTRANSC `.ips`, `.crash`, or Jetsam report is present in the Mac diagnostic
report locations, and the physical iPad is not currently visible to
`devicectl`/`xcdevice`. Therefore the exception type, termination reason,
crashed thread, and top frames are **not yet known**. `FigApplicationStateMonitor
err=-19431` is not classified as the crash cause; it also occurred in the
previously working Phase 3.1 media path without an associated functional
failure.

Two runtime executor assumptions introduced during Phase 4.4 were nevertheless
unsafe candidates: recorder interruption/route notifications and thermal-state
notifications called `MainActor.assumeIsolated` from notification closures.
Those assumptions can trap if delivery is on the main thread but not recognized
as the MainActor executor. Both now extract Sendable values and enter the main
actor with `Task { @MainActor ... }`. This is a concrete risk removal, **not a
claim that it was the observed crash** until a report or physical reproduction
confirms it.

The deferred storage-construction `fatalError` remains. There is no evidence
linking it to this incident; it should become a recoverable launch error before
beta, but it was not mixed into this recovery without crash evidence.

## Core ML finding and restoration

The pre-incident device framework was definitely built with:

```text
GGML_METAL=ON
WHISPER_COREML=ON
WHISPER_COREML_ALLOW_FALLBACK=ON
```

Binary evidence included a hard `CoreML.framework` load, exported
`whisper_coreml_*` symbols, and the `-encoder.mlmodelc` lookup string. Pinned
whisper.cpp v1.9.4 calls `whisper_coreml_init` from every `whisper_init_state`
when `WHISPER_USE_COREML` is compiled. When the sibling encoder is absent,
fallback ON permits state initialization to continue, but the framework still
performs and logs the failed lookup each time.

The old lookup therefore explains the repeated console message. Because
fallback was compiled in, the message alone does **not** prove the Accurate run
failed. The checked-in old binary was dated before the successful W3 experiment,
so Core ML support may also have been present during W3; no separately archived
W3 framework checksum exists to prove otherwise.

Production has now been rebuilt from the same pinned revision:

```text
whisper.cpp v1.9.4
commit 927cfce34f31707e17f2bff35c349632fb9e2c3a
GGML_METAL=ON
WHISPER_COREML=OFF
WHISPER_COREML_ALLOW_FALLBACK=OFF
```

The rebuilt device binary:

- is arm64;
- links Metal and Accelerate;
- does not link CoreML;
- exports no `whisper_coreml_*` symbols;
- contains no `-encoder.mlmodelc` lookup string.

The reproducible build applies the tracked `metal-only-xcframework.patch` to a
copy of the pinned upstream packaging script. Both the build wrapper and app
packaging verifier fail if Core ML returns or Metal is absent. Core ML enum/data
decoding remains only for historical run compatibility; unavailable Core ML is
no longer offered by Engine Lab.

## Accurate preset

Product Accurate remains an immutable alias for the physically successful W3
configuration:

```text
preset_id                 accurate
model                     small.en
backend                   metal
use_gpu                   true on device
flash_attention           true
carry_previous_context    false
no_context                true
vad                        true
vad_model                  Silero v6.2.0, size/hash verified
timestamps                 true
translate                  false
initial prompt             absent
```

`EngineConfigurationRecord`, `EngineRuntimeDetails`, and `run.json` retain these
values. VAD experiments fail preflight when the verified VAD model is absent;
they do not silently fall back.

## Recorder recovery changes

The proven production audio configuration was not changed:

```text
AVAudioRecorder
AVAudioSession .playAndRecord
mode .measurement
Bluetooth HFP only
active physical route sample rate
AAC-LC, mono, 96 kbps, high quality
one minimal AAC fallback for OSStatus -50 / prepare failure
```

The 4.4 resource guards remain live-state checks rather than persistent locks.
Transcription cleanup resets `isTranscribing` in a task `defer`; Whisper model
use is released on success, cancellation, runtime failure, and other thrown
errors. A failed run therefore must not permanently block recording.

Recorder notification delivery was changed as described in Crash evidence.
Lifecycle diagnostics now retain the latest 40 transitions with category, mode,
sample rate, input channels, input/route, and app-level playback/transcription
state at record request. This is bounded development evidence and does not alter
audio settings or recording media.

Physical audio reliability remains **unverified for this recovery build**.

## Navigation recovery

`AppModel` remains one `@StateObject` above the split view; changing destinations
does not recreate the recorder, player, engines, model store, or library store.
The custom sidebar Buttons were replaced with native `List(selection:)` rows.
A top-level selection still invalidates only the nested detail navigation stack.
This removes custom row-button behavior while preserving Library search/filter
state and service ownership.

Physical navigation reliability remains **unverified for this recovery build**.

## Phase 4.4 change disposition

| Change | Class | Disposition |
| --- | --- | --- |
| Atomic source publication | storage/data safety | retained |
| Atomic run publication | storage/data safety | retained |
| Strict canonical decoding | validation | retained |
| Historical-root resolution | storage correctness | retained |
| Model/VAD use leases | resource safety | retained; release paths re-audited |
| Off-main normalization/quality analysis | runtime performance | retained |
| Full-PCM capacity reservation | memory optimization | retained; no new PCM work |
| Record/play/transcribe conflict guards | runtime ownership | retained; diagnostics added |
| Recorder finalization state guard | AVFoundation lifecycle | retained pending physical evidence |
| Recorder/thermal `assumeIsolated` callbacks | concurrency/runtime | replaced with explicit MainActor tasks |
| Custom sidebar buttons | UI/navigation | replaced with native List selection |
| Core ML-capable production XCFramework | transcription runtime | replaced with Metal-only build |
| Atomic storage and canonical contract V1 | contract/storage | unchanged |

## Physical isolation matrix

The following results cannot be filled without the physical iPad and must not
be inferred from simulator or unit tests:

| Test | Result |
| --- | --- |
| Known-good source + Fast | Pending physical test |
| Same known-good source + Accurate | Pending physical test |
| Disposable 30-second recording playback | Pending physical test |
| Same recording + Fast | Pending physical test |
| Same recording + Accurate | Pending physical test |
| Five-minute pause/resume playback | Pending physical test |
| Library -> Source -> Transcript -> Settings | Pending physical test |
| Settings -> Library -> Record | Pending physical test |
| Ten-minute lock/app-switch recording | Pending physical test |

Incident recovery is **implemented but not physically accepted**. It must not be
called fixed until the matrix passes and the latest crash/Jetsam report is
collected if another termination occurs.

## Build and test verification

Host-side verification completed on 2026-10-07:

- Swift package: 70 tests in 9 suites passed;
- Python: 42 tests passed, including the shell-wrapper syntax checks;
- clean generic-iPad Debug build passed;
- clean generic-iPad Release build passed;
- Release app packaging verification passed;
- the Release executable references `@rpath/whisper.framework/whisper` and has
  `LC_RPATH @executable_path/Frameworks`;
- the embedded device framework is arm64 and is present at
  `ULTRANSCWorker.app/Frameworks/whisper.framework/whisper`;
- the embedded framework links Metal and does not link Core ML;
- `git diff --check` passed.

The Release verification used an unsigned generic-device build, so consistent
device code signing still belongs to the physical install gate. These host-side
results prove build/package/test properties only; they do not replace the
physical isolation matrix above.
