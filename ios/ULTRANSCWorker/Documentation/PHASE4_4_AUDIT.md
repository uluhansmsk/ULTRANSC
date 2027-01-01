# Phase 4.4 Architecture Audit

Date: 2026-10-06  
Baseline branch: `main`  
Baseline commit: `422de3a60c05d5f3c9c154057a8bce89f2cf3560`

This audit covers the native iPad application, Share Extension, portable V1
contracts, and Python compatibility surface. It deliberately does not add
Phase 5 features or change Fast, Accurate, or Academic recognition behavior.

## Baseline

The checkout was already a large uncommitted Phase 1-4.3 working tree: the
native `ios/`, portable `contracts/`, Python contract modules, fixtures, and
tools were untracked relative to the old repository commit. Phase 4.4 preserved
those changes and did not reset or overwrite them.

Initial verification:

| Check | Baseline result |
| --- | --- |
| Swift package tests | 59 tests, 8 suites passed |
| Python tests | 42 passed |
| Debug generic iOS device build | Passed |
| Release generic iOS device build | Passed |
| Share Extension | Passed as an embedded dependency of the app build |
| Whisper packaging verifier | Passed: reference, runpath, embedded framework, arm64 |
| Release app size | 7.8 MB without model weights |
| Release app executable | 3,877,592 bytes at baseline |
| Embedded Whisper binary | 4,131,640 bytes |

Baseline warnings were a mixture of Xcode/CoreSimulator environment noise and
real strict-concurrency warnings in recorder notifications, thermal monitoring,
the experimental fragmented writer, and a captured Whisper VAD URL. The owned
warnings were fixed. Complete strict-concurrency checking is now enabled for
both app configurations.

## Runtime architecture

```text
ULTRANSCWorkerApp
└── AppModel (@MainActor; product orchestration)
    ├── PreferencesStore (@MainActor; UserDefaults-backed preferences/contexts)
    ├── LibraryStore (actor; filesystem discovery and source metadata)
    ├── ManagedSourceImporter (actor; Files/recording/share adoption)
    ├── PendingImportStore (actor; App Group handoff)
    ├── LectureRecorder (@MainActor; production AVAudioRecorder owner)
    ├── AudioPlayerController (@MainActor; one AVAudioPlayer)
    └── LabViewModel (@MainActor; transcription orchestration)
        ├── AppleSpeechEngine (actor; Fast)
        ├── AppleDictationEngine (actor; Academic)
        ├── WhisperCppEngine (locked native callback state; Accurate)
        ├── WhisperModelStore (actor; model files and active-use leases)
        ├── RunStore (actor; per-source run publication/history)
        └── ThermalMonitor (@MainActor)

Share Extension
└── copies one supported audio file into App Group/PendingImports
    └── writes pending.json last
        └── main app adopts through ManagedSourceImporter
```

The application has two intentionally global system resources:

- `AVAudioSession.sharedInstance()`, governed by the exclusive recording
  policy documented below;
- whisper.cpp's process-global log callback, protected by the engine's single
  active-state claim for both model tests and inference.

There is no cyclic object ownership. Long-lived closures use weak ownership.
`AppModel` is central, but its role is orchestration rather than persistence or
engine implementation. `LabViewModel` remains somewhat broad (UI state,
orchestration, model actions), but splitting it in this phase would be a
speculative rewrite.

### Data flow

```text
Recorder / Files picker / Open URL / Share Extension / Legacy adoption
                            │
                            ▼
                 ManagedSourceImporter
                            │
                  complete hidden staging
                            │ atomic rename
                            ▼
                    Jobs/<job-id>/
                            │
                    LibraryStore scan
                            │
                  LabViewModel + engine
                            │
                   canonical result V1
                            │
                   complete run staging
                            │ atomic rename
                            ▼
            Jobs/<job-id>/runs/<run-id>/
```

Playback and transcript reading load source/run content lazily from Source
Detail. Library rows use lightweight metadata and do not parse every transcript.

## Persistent layout

Current application container:

```text
Application Support/ULTRANSC/
├── Jobs/
│   └── <job-id>/
│       ├── source.<ext>          authoritative user media
│       ├── job.json              canonical V1 job
│       ├── source.json           mutable local display metadata
│       └── runs/
│           └── <run-id>/
│               ├── run.json
│               ├── result.json   canonical V1 result (completed runs only)
│               ├── transcript.txt
│               ├── transcript.srt
│               ├── engine-output.json
│               ├── quality.json  optional
│               └── failure.json  failed Whisper runs only
├── Staging/<import-id>/
│   ├── source.<ext>
│   └── intake.json
├── ActiveRecordings/<session-id>/
│   ├── recording.m4a
│   └── session.json
├── WhisperModels/
│   ├── ggml-small.en.bin
│   └── ggml-silero-v6.2.0.bin
├── Imports/                       legacy, read/adopt compatibility
└── Bundles/                       legacy, read/adopt compatibility
```

Additional discovered historical roots are:

- the parent Application Support directory (`Jobs/`, `Imports/`, `Bundles/`);
- `Documents/ULTRANSC/`;
- App Group `group.com.ultransc.worker/PendingImports/<import-id>/`.

The library now resolves a job identity to one concrete directory, preferring
the current root in discovery order. Loading, metadata writes, run history, new
run publication, run deletion, and source deletion all use that same resolved
root. A job can no longer be listed from a historical root while being mutated
under the current root. Duplicate IDs prefer current storage consistently and
never mutate the shadowed historical copy.

## Ownership and resource policy

### Audio session

Recording is exclusive because audio preservation is the top priority:

- starting recording stops playback and is rejected while transcription runs;
- starting transcription is rejected while the recorder is preparing,
  recording, paused, interrupted, stopping, or finalizing;
- playback is rejected while recording is active;
- only one `LectureRecorder` and one `AVAudioPlayer` exist in `AppModel`.

Fast/Academic/Accurate remain one-run-at-a-time. `WhisperCppEngine` now also
rejects a concurrent model test or a second inference at the native resource
boundary.

### Cancellation matrix

| Operation | Cancellation behavior | Preserved | Terminal state / cleanup |
| --- | --- | --- | --- |
| Fast / Apple Speech | Cancels analyzer and result task | Source audio | Cancelled run sidecar when writable; no result.json |
| Academic / Dictation | Same as Fast | Source audio | Same |
| Accurate / Whisper | Abort callback plus Swift task cancellation | Source and verified models | Native context/state freed by `defer`; no partial result |
| Whisper audio decode | Checks cancellation per sample buffer | Source audio | Reader is explicitly cancelled while still reading |
| Files import | Checks after copy, during hash, after duration, before publish | Staged source copy | `interrupted` intake, retryable |
| Model hash/import | Checks cancellation per 4 MB block | Existing installed model | Hidden temporary import removed; replacement is atomic |
| Share Extension copy | Extension lifecycle controlled | Source app file | Descriptor is written last; caught failures remove partial directory |
| Recording finalization | Intentionally not user-cancellable | Active recording file | Validates duration/bytes before adoption |
| Playback preparation | Synchronous and stoppable | Source audio | Player released on stop/source switch |
| Library rebuild | Reconstructs from disk | All persistent data | No authoritative cache to corrupt |

Run and source publication use hidden same-volume staging directories and a
final rename. `run.json` is written last within run staging. A crash cannot expose
a half-written current source/run through normal scans. Existing run identities
are never overwritten.

## Lifecycle model

The persisted run contract intentionally contains only terminal states:

```text
completed  -> result.json must decode and pass V1 validation to be readable
failed     -> optional failure.json, never a fake result.json
cancelled  -> no canonical result.json
```

`waiting` and `running` are live UI state, not persisted as if recoverable work
still existed after process death. Quality warnings are `quality.json`/UI state;
they do not alter canonical result status.

Source UI state is derived:

```text
no terminal run                         ready
active in-memory task                   transcribing
completed run + result file present     completed
latest failure/cancellation             failed/needs attention
completed run with missing result       failed/needs attention
```

Run loading additionally rejects a run whose `job_id` or directory `run_id`
does not match its storage location. A decoded canonical result is exposed only
after contract validation.

## Contract parity

`ultransc.job` V1 and `ultransc.result` V1 were not changed.

The audit found one real Swift/Python discrepancy: synthesized Swift `Codable`
accepted unknown V1 keys while Python rejected them. Swift now rejects unknown
keys at every canonical boundary (job, source, result, result source, engine,
metrics, and segment). Tests cover unknown top-level and nested keys.

Verified common behavior includes:

- canonical UUIDv7 shape/version/variant;
- RFC 3339 timestamps;
- single safe relative filenames and traversal rejection;
- integer, non-negative millisecond timing;
- contiguous ordered, non-overlapping segments;
- empty transcript support;
- newline/text normalization and Unicode preservation;
- lowercase SHA-256 and optional pre-transport integrity;
- unknown-field rejection;
- deterministic LF-terminated TXT and SRT projections.

The checked-in Swift bundle fixture passes the producer-neutral Python validator
byte-for-byte for TXT and SRT. Engine/run diagnostics remain outside canonical
V1.

## Concurrency findings

Complete strict-concurrency checking is enabled in Debug and Release. Concrete
fixes include:

- notification callbacks extract Sendable interruption values before entering
  `MainActor`;
- thermal/device reads obey main-actor isolation;
- the experimental writer's non-Sendable AVFoundation resources remain on its
  serial queue without crossing Sendable closures;
- Whisper's optional VAD URL is captured immutably before detached inference;
- CPU-heavy segment normalization and transcript quality analysis run off the
  main actor;
- native Whisper model tests and inference share a single active-state claim;
- source/run deletion and model replacement are rejected while their resources
  are active;
- UI progress callbacks explicitly return to `MainActor`.

No `@unchecked Sendable` was added to silence new production warnings.
`WhisperCallbackState` and the experimental fragmented recorder retain existing
unchecked conformances with documented lock/serial-queue confinement.

## Recorder and playback audit

The production recorder remains `AVAudioRecorder` with the physically proven
Phase 3.1 configuration. The fragmented writer remains experimental and is not
selectable.

Recorder hardening verified:

- explicit state-machine transitions;
- active-route sample rate and mono AAC settings;
- `prepareToRecord()` and `record()` Boolean checks;
- stage diagnostics and one deliberate minimal AAC fallback;
- interruption and route observers;
- five-second atomic checkpoints and health/storage checks;
- file growth monitoring;
- recovery scan never deletes artifacts automatically;
- finalization now refuses an impossible state transition;
- nonfatal checkpoint failures become a visible warning while audio continues;
- recorder/session references are released after completion/failure.

Playback owns one player, bounds seeks, stops when switching sources/deleting,
and uses a timer only while playing. Transcript-to-playback lookup is binary
search, not a per-tick linear scan.

Remaining recorder risk: an abruptly killed `AVAudioRecorder` process may leave
an M4A that the container cannot finalize. The recovery scanner preserves and
offers any artifact, but only physical hard-kill testing can establish how much
audio the current OS/device combination recovers. The fragmented backend must
not replace the proven recorder until its physical QA matrix passes.

## Whisper and model resources

Pinned native dependency:

- upstream: `ggml-org/whisper.cpp`;
- tag: `v1.9.4`;
- commit: `927cfce34f31707e17f2bff35c349632fb9e2c3a`;
- integration: locally built dynamic XCFramework;
- device slice: arm64;
- runtime reference: `@rpath/whisper.framework/whisper`;
- models are not bundled and there is no production network dependency.

Whisper context/state and PCM lifetimes are bounded to a run. Native context and
state are freed exactly once by `defer` on success, failure, and cancellation.
Model/VAD files receive actor-owned use leases, so active resources cannot be
replaced or deleted. Imports verify expected size and SHA-256 before atomic
replacement, preflight available disk space, and clean temporary files.

Verified model hashes are cached only in memory and only while file size and a
non-nil modification date remain unchanged. A relaunch or changed fingerprint
forces a full hash, avoiding a 488 MB reread before every run in one app session
without making the cache authoritative.

Whisper logs are bounded to 200 entries. Persisted failure paths use filenames,
and captured model-directory paths are redacted as `<models>`. Transcript text
is not logged by default.

### PCM memory

Whisper currently requires one full Swift `[Float]` of 16 kHz mono PCM:

| Duration | PCM bytes (decimal) | Approximate MiB |
| --- | ---: | ---: |
| 10 minutes | 38,400,000 | 36.6 |
| 1 hour | 230,400,000 | 219.7 |
| 2 hours | 460,800,000 | 439.5 |
| 3 hours | 691,200,000 | 659.2 |

AVAssetReader writes directly into that array; the C API receives its existing
buffer with `withUnsafeBufferPointer`, so there is no deliberate Data -> Float
array -> C-buffer triplication. Capacity is reserved from the asset timeline (up
to six hours) to prevent repeated array reallocations/copies. This is acceptable
for the proven M1/8 GB Small model path but remains the largest memory risk.
External chunk/stitch or Medium work is deliberately deferred.

## Performance and wakeups

- 500 synthetic sources and 1,000 runs reconstruct from disk in about 2.3-2.9
  seconds on this Mac test environment, under the 10-second regression limit.
- Library startup reads metadata/run sidecars, not full transcript results.
- Directory size calculation still enumerates generated files during refresh;
  this is acceptable now but should be measured before adding Phase 5 grouping
  and bulk operations.
- Quality analysis is roughly O(6n) for 3-8 word n-grams and runs once after a
  Whisper result, off the main actor.
- Recorder meter: 5 Hz while recording; durable health/checkpoint work: every
  five seconds.
- Player position: 4 Hz only while playing.
- Transcription elapsed time: 1 Hz only while transcribing.
- Speech asset polling: 4 Hz only during an active asset download.
- There is no continuous library scan, repeated background hash, or telemetry.

## Preferences

| Key | Type | Default | Primary consumer |
| --- | --- | --- | --- |
| `default_language` | String | `en-US` | import/record/transcription |
| `default_mode` | enum | Fast | product transcription preset |
| `auto_transcribe_recordings` | Bool | false | recorder adoption |
| `automatic_transcription_choice` | enum | use default | legacy Ask/use-default behavior |
| `last_explicit_mode` | optional enum | nil | remembered explicit choice |
| `default_vocabulary_profile_id` | String | general | transcription context |
| `default_context_id` | String | general | recorder UI |
| `recording_quality` | String | lecture | reserved fixed-quality preference |
| `show_timestamps` | Bool | true | transcript reader |
| `keep_screen_awake_while_transcribing` | Bool | true | run orchestration |

Engine Lab state is in-memory and cannot mutate the fixed Accurate product
preset. Unknown/invalid stored preference payloads safely fall back to defaults.
The two reserved/legacy preference fields are retained for compatibility rather
than removed during an audit.

## Findings and actions

| Severity | Component | Finding / risk | Action | Fixed? |
| --- | --- | --- | --- | --- |
| Critical | Run storage | Visible run directory could be partially written/overwritten | Hidden staging, atomic rename, identity collision rejection | Yes |
| Critical | Source import | Visible job directory was created before source/metadata completion | Hidden staging and atomic same-volume publication | Yes |
| High | Legacy roots | Listed historical job could load/mutate/write runs in current root | Single deterministic job-directory resolver used everywhere | Yes |
| High | Model store | Model/VAD could be deleted during native use | Actor use leases guard replace/delete | Yes |
| High | Contract | Swift accepted fields Python rejects | Strict unknown-field decoding | Yes |
| High | Storage capacity | `importantUsage` can return zero despite usable capacity | Safe fallback to general volume capacity | Yes |
| High | Resource conflicts | Record/play/transcribe could compete for AVAudioSession/resources | Explicit exclusive recording policy | Yes |
| High | Whisper | Model test and inference could contend for global callback/resources | Shared active-state claim | Yes |
| Medium | Concurrency | Notification/AV capture/mutable capture warnings | Isolation-safe values and serial ownership | Yes |
| Medium | Main actor | Segment normalization/quality analysis could block UI | Detached Sendable computation | Yes |
| Medium | Run truth | Completed run could expose missing/invalid canonical result | Validated lazy result and non-navigation warning state | Yes |
| Medium | Recorder | Delegate could finalize from an impossible state | Guarded transition; preserve recovery artifact | Yes |
| Medium | Model I/O | Full model rehashed before every same-session run | Fingerprint-bound in-memory verification cache | Yes |
| Medium | Whisper memory | Full 3-hour PCM is about 659 MiB plus model/runtime | Removed avoidable growth copies; external chunking deferred | Partial/deferred |
| Medium | Launch | Storage construction still uses `fatalError` on unrecoverable initialization failure | Requires recoverable app-composition error screen | Deferred |
| Medium | Navigation | Phase 4.3 top-level reset is logically coherent but not physically validated | Included in physical QA matrix | Deferred QA |
| Low | Share storage | Hard-killed extension may leave descriptorless directory | Invisible and non-destructive; bounded cleanup policy deferred | Deferred |
| Low | Library refresh | Generated-size enumeration is repeated | Measure after Phase 5 scale before adding an index/cache | Deferred |
| Cleanup | Phase 2 code | Old UI/import/bundle writer was still compiled | Excluded from production target; source retained for history | Yes |

No known code-path now deletes source media because a downstream artifact,
transcript, model, or metadata write failed. User-initiated source deletion
remains explicitly destructive by design.

## Dead, experimental, and compatibility code

- Production: `AppModel`, `MainContentView`, `ManagedSourceImporter`,
  `LibraryStore`, `RunStore`, production engines, recorder/player.
- Experimental but intentional: `FragmentedRecorderEngine`, raw Whisper Engine
  Lab configuration and diagnostics.
- Legacy compatibility: discovery/adoption of `Imports/`, `Bundles/`, alternate
  `Jobs/`, pre-`run.json` results, and Phase 4 experimental run metadata.
- Excluded from the production target but retained in source history:
  `WorkerViewModel`, `ContentView`, `LabContentView`, `LegacySourceImporter`, and
  `LegacyBundleWriter`.

Legacy paths should be retired only after an explicit migration release has
physically inventoried old containers, adopted/exported all accessible user
data, and tested downgrade/restore behavior.

## Compiler, analyzer, and test results

Final local verification:

| Check | Result |
| --- | --- |
| Swift package tests | 68 tests in 9 suites passed (after final root-collision test) |
| Python tests | 42 passed |
| Swift/Python fixture validation | Job/result parsed; TXT/SRT byte-for-byte match |
| Debug generic iOS device clean build | Passed |
| Release generic iOS device clean build | Passed |
| Share Extension scheme clean build | Passed |
| Complete strict-concurrency build | Passed; no owned concurrency warnings |
| Xcode Analyze | Passed |
| Whisper package verifier | Passed; correct reference/runpath/embed/arm64 |

The unsigned Release artifact used for packaging verification is 7.8 MB. Its
final app executable is approximately 3.94 MB and the embedded Whisper binary is
4,131,640 bytes. Signing consistency was not tested on the unsigned audit build;
the verifier correctly reported that it skipped that check.

Remaining diagnostics are Xcode/CoreSimulator service messages in this sandbox
and AppIntents metadata extraction being skipped because the app has no
AppIntents dependency. They are not ULTRANSC runtime warnings.

No additional linter/toolchain was installed. Compiler diagnostics, strict
concurrency, Swift/Python suites, packaging inspection, and Xcode Analyze were
used instead.

## Physical-device QA (Phase 4.3 + 4.4)

Phase 4.4 makes no new physical-device claims. Before Phase 5:

1. Launch to Library; confirm prior current and historical sources/runs.
2. Navigate Library -> Source -> Transcript -> Settings, then Settings ->
   Library, Record -> Settings, and nested Library -> Record.
3. Relaunch after selecting each default preset; confirm persistence.
4. Transcribe one short real source with Fast.
5. Transcribe the same source with Accurate; confirm exact Small/Metal/VAD on,
   no-context/Flash Attention configuration in run diagnostics.
6. Run a short Academic transcription and confirm it remains Experimental.
7. Record five minutes; pause/resume; stop; play; transcribe.
8. Record while locking/unlocking and switching apps; confirm duration and
   recovery checkpoint updates.
9. With disposable audio, test interruption and force-termination recovery;
   never use the only copy of valuable lecture audio.
10. Import via Files picker and Share Extension; confirm each appears once and
    transcribes.
11. Seek audio from transcript segments and switch sources rapidly.
12. Cancel Fast and Accurate runs; confirm no result.json is published and a
    retry succeeds.
13. Attempt to delete an active source/model; confirm rejection and intact data.
14. Rebuild Library Index and confirm current/historical counts and metadata.
15. Relaunch; confirm Library, settings, model status, and recovered items remain
    coherent.

## Executive assessment

| Area | Score | Reason |
| --- | ---: | --- |
| Architecture | 8/10 | Clear source/run/engine boundaries; orchestration view model is broad but understandable |
| Data safety | 9/10 | Atomic source/run publication, preserved staging/recovery, guarded deletion; hard-kill M4A remains device-dependent |
| Concurrency | 9/10 | Complete checking is clean; native callbacks have explicit confinement |
| Recording | 8/10 | Proven stable backend plus checkpoints/health/recovery; crash-container behavior needs physical torture test |
| Transcription | 9/10 | Three engines share contract semantics; Accurate resources/cancellation are bounded |
| Storage | 9/10 | Filesystem authoritative and reconstructible; consistent multi-root resolution |
| Library | 8/10 | Deterministic rebuild and large fixture; directory-size scan may need later optimization |
| Navigation | 7/10 | Architecture is coherent and tests/builds pass; Phase 4.3 changes still need iPad QA |
| Performance | 8/10 | Main-thread heavy work removed; full Whisper PCM remains deliberately bounded but large |
| Maintainability | 8/10 | Strict contract boundaries/tests; central orchestration and legacy surface remain manageable debt |
| Release readiness | 7/10 | Code/build audit is strong; physical Phase 4.3/4.4 matrix is still mandatory |

## Phase 5 readiness

**Yes, the current source/run/storage architecture is safe to extend with user
titles, tags, collections, sorting, grouping, and multi-select after the physical
QA matrix above passes.** The filesystem remains authoritative, `source.json`
already supports atomic mutable metadata, job/run identities are stable, and
Library state can be reconstructed without an index database.

Archive/trash should be designed as an explicit recoverable storage operation,
not as immediate deletion hidden behind metadata. Multi-select destructive
operations need per-item failure reporting and must use the same resolved job
location. Those are Phase 5 behavior designs, not reasons to rearchitect current
storage first.

The only prerequisite that blocks declaring release readiness—not Phase 5 code
design—is physical validation of the Phase 4.3 navigation/preset changes and the
recording/import/cancellation checks listed above.
