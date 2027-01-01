# Phase 3.2 recording safety notes

## Selected recorder

The product Record button continues to use `LectureRecorder`, backed by
`AVAudioRecorder`. This is the physically validated Phase 3.1 implementation.
It writes AAC-LC, mono, 96 kbps (with the existing minimal-settings fallback)
at the active audio route's sample rate.

An isolated `FragmentedRecorderEngine` prototype uses `AVCaptureAudioDataOutput`
and `AVAssetWriter` to write fragmented AAC in a QuickTime container. Its first
fragment target is 1 second and later fragments are 10 seconds. It is not
selectable and must not become the default until the physical QA matrix below
passes. Successful `finishWriting` produces an ordinary finalized movie; after
abrupt termination, recoverability is bounded by fragments already committed.

## Stable recorder failure/recovery expectations

`AVAudioRecorder` incrementally writes media data, but an M4A container is not
guaranteed to be finalized after process death. ULTRANSC therefore never labels
an interrupted file recoverable merely because it exists.

| Event | Expected handling | Physical verification |
| --- | --- | --- |
| Normal Stop | Stop, finalize, inspect duration/size, adopt | Required |
| Background / lock | Background-audio entitlement keeps active capture eligible | Required |
| Audio interruption | Checkpoint event; resume only when the session permits | Required |
| Input route change | Checkpoint and visible warning | Required |
| Force quit / crash / debugger kill | Preserve session directory; reopen asset on next launch | Required; M4A may be unreadable |
| Low storage | Warn below 1 GB; refuse start or stop/finalize at 250 MB | Safe controlled test required |

The app scans every nonempty active-session audio file at launch. Readable files
offer Keep, Play, Transcribe, and Delete. Files that AVFoundation cannot open
remain visible and offer reinspection and raw export. ULTRANSC never deletes an
interrupted recording automatically.

## Checkpoints and health

Every five seconds, while recording, ULTRANSC atomically replaces `session.json`
with small health metadata: last checkpoint, backend, relative media filename,
elapsed time, input route, sample rate, current byte count, available capacity,
and inferred capture-session activity. It does not hash active media.

The watchdog checks that the file exists and grows. After a 30-second grace
period without growth during active recording, it displays a critical warning.
Paused and interrupted states do not expect file growth. Storage uses the
volume's capacity for important usage. At the critical threshold the stable
recorder stops and finalizes rather than waiting for an uncontrolled write
failure.

## Runtime warning classification

| Warning | Classification after code audit |
| --- | --- |
| `ProgressView` out-of-bounds | ULTRANSC bug fixed: every determinate progress and playback slider value is finite and clamped before reaching SwiftUI. |
| `Gesture: System gesture gate timed out` | No custom gestures remain. Run-row context menus were removed; row navigation, swipe deletion/export, slider, and transcript buttons use native controls. Physical confirmation required. |
| `updateVisibleMenuWithBlock` with no visible menu | ULTRANSC has no direct call. The run-row SwiftUI context menu that could trigger it was removed. If it remains, classify as SwiftUI/UIKit framework noise. |
| `FigApplicationStateMonitor err=-19431` | No corresponding recording/playback failure was found in the physically working Phase 3.1 flow. Treat as AV media-system noise unless QA correlates it with an observable failure. |

## Physical QA

Use disposable recordings for termination and low-storage tests. Test both
portrait and landscape, and capture the console around each transition.

1. Record five minutes, Stop, play start/middle/end, adopt, and transcribe Fast.
2. Record fifteen minutes; lock, unlock, switch apps, return, and verify duration.
3. Pause/resume at least three times and verify the final timeline has no lost
   active sections.
4. Trigger Siri or another legitimate audio interruption; record whether the
   app resumes or presents Resume.
5. With nonessential test data only, approach the 1 GB warning threshold. Do not
   risk existing recordings to force the 250 MB stop threshold.
6. Make a disposable stable-backend recording, wait several minutes, force quit,
   relaunch, and test Play/Keep/Export Raw. Repeat with debugger termination.
7. In a development build that exposes the experimental backend, repeat step 6
   and verify playable duration is within one fragment interval of termination.
   Do not promote it unless pause/resume, lock, interruptions, quality, size,
   battery, thermal load, playback, and transcription also pass.
8. Record one real 1-3 hour lecture. Verify health remains current, storage is
   plausible, Stop finalizes, the whole file plays, Library adoption succeeds,
   and Fast transcription covers the complete duration.
