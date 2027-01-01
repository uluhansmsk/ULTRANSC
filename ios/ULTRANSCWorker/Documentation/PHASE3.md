# Phase 3 storage and intake

All producer paths converge on `ManagedSourceImporter` and the same `Jobs/<job-id>` layout:

```text
Application Support/ULTRANSC/
├── ActiveRecordings/<session-id>/
│   ├── recording.m4a
│   └── session.json
└── Jobs/<job-id>/
    ├── source.m4a
    ├── job.json
    ├── source.json
    └── runs/<run-id>/...

App Group group.com.ultransc.worker/
└── PendingImports/<import-id>/
    ├── audio.<extension>
    └── pending.json
```

`session.json`, `source.json`, and `pending.json` are noncanonical local sidecars. Canonical `ultransc.job` V1 and `ultransc.result` V1 are unchanged.

The Share Extension only validates and copies one audio file. The main app performs hashing, deduplication, media-duration inspection, job creation, and adoption on activation.

## Recording format

The single Lecture preset uses AAC-LC in M4A, mono, 44.1 kHz, 96 kbps, high encoder quality, and long-term-average bitrate. The payload estimate is about 43.2 MB/hour before small container overhead. `AVAudioRecorder` is used because it provides incremental file writing, pause/resume, elapsed time, metering, and durable finalization without a custom audio graph.

## Recovery

An active-session marker is written before capture and checkpointed about every five seconds and on state/event changes. Relaunch scans `ActiveRecordings`; playable nonempty audio is offered as recovered content. Recovery is never deleted without a user action. Successful adoption hashes and copies the finalized file into `Jobs`, then removes the exact active-session directory.

## Legacy data

Phase 2 `Imports/` and `Bundles/` are left untouched. Deterministic migration is unsafe because those directories do not contain the run identity, thermal record, and exact engine configuration required by Phase 2.5. Settings reports their presence. Current `Jobs/` entries remain readable; missing `source.json` receives an in-memory compatibility view.

## `.ultransc` investigation

A custom document package was not introduced. The run directory is already a transparent, portable bundle accepted by Python, while a package would add Uniform Type declarations and file-provider edge cases without improving canonical compatibility. It can later be added as an export-only convenience without changing on-disk storage.
