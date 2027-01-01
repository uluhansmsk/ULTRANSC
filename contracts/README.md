# ULTRANSC contract V1

This document is normative for the portable boundary between ULTRANSC producers,
transcription engines, workers, and consumers. The Python reference implementation
is in `ultransc/contracts.py`; the examples in `examples/` must parse with it.

## Authority and ownership

`result.json` is the authoritative transcript. `transcript.txt` and
`transcript.srt` are deterministic projections of its canonical `segments` and
must never be edited independently. Raw engine output may be retained as a
diagnostic artifact, but it is not an ULTRANSC transcript schema.

A producer creates a complete job locally. No Mac registration step is required.
The producer also supplies immutable source provenance and any initial metadata.
`job_id` links a result to its job; result files do not duplicate job metadata.

## Common rules

- JSON is UTF-8. Contract objects reject unknown fields in V1.
- `schema` is exactly `ultransc.job` or `ultransc.result`; `version` is the JSON
  integer `1`. Other names and versions must be rejected, not guessed.
- `job_id` is a canonical lowercase RFC 9562 UUIDv7 string. It is the only
  authoritative identity. Dates, courses, titles, and file names are labels.
- Times ending in `_ms` are non-negative JSON integers measured from the start
  of the source in milliseconds. Wall-clock values are RFC 3339 timestamps with
  a UTC offset or `Z`.
- `language` is a BCP 47-style tag such as `en`, `it`, or `en-US`.
- Every file field is one safe, relative bundle file name: nonempty; not `.` or
  `..`; and containing no `/`, `\\`, or NUL. Absolute paths and traversal are
  invalid. V1 does not express nested paths.
- Optional fields may be omitted. A field explicitly set to `null` is not a
  substitute for omission unless this document says otherwise.

## `ultransc.job` V1

Required fields:

| Field | Meaning |
| --- | --- |
| `schema`, `version` | Exact discriminator and version above. |
| `job_id` | Producer-generated UUIDv7. |
| `created_at` | Time the producer created the job. |
| `language` | Requested recognition language. |
| `engine` | Open portable identifier, normally `auto` or an engine id. |
| `source` | Source description below. |

`source` requires `origin` and `file`. `origin` is an open portable identifier,
not a closed enum; examples are `mac_queue`, `url_download`, `ipad_recorder`,
`ipad_files`, and `ipad_share`. `file` is the audio file inside the bundle.
Optional source fields are `original_filename`, non-negative integer `bytes`,
lowercase 64-hex `sha256`, and `recorded_at`. A producer may omit size and hash
while recording or importing. Before a bundle is published to another device,
both `bytes` and `sha256` are required by the transport rule.

`metadata` is an optional JSON object owned by the producer. It may contain
course, lecture, human-facing date, or future producer data; no course field is
required. Values must be finite JSON values. `vocabulary` is an optional ordered
array of nonempty UTF-8 strings supplied as recognition hints. Engines may be
unable to honor hints, so hints do not change output semantics.

## `ultransc.result` V1

Required fields:

| Field | Meaning |
| --- | --- |
| `schema`, `version` | Exact discriminator and version above. |
| `job_id` | UUIDv7 of the corresponding job. |
| `status` | Exactly `completed` in V1. Failures are queue state, not partial canonical results. |
| `language` | Language actually used/reported by the engine. |
| `engine` | Object with required open `id` and optional nonempty `version`. |
| `source` | Object with `file`, `duration_ms`, and optional `bytes`/`sha256`. |
| `segments` | Ordered array of canonical segments; it may be empty. |
| `metrics` | `started_at`, `completed_at`, and non-negative `processing_ms`. |

The result source identifies the bytes transcribed without repeating provenance
or job metadata. If the job supplies `bytes` or `sha256`, an adapter copies them
unchanged. Engine-specific details remain in raw engine artifacts, not canonical
segments.

Each segment requires `index`, `start_ms`, `end_ms`, and `text`; `confidence` is
optional and ranges from 0 through 1. Indexes are contiguous from zero. Times are
non-negative, `start_ms <= end_ms`, segments are ordered and non-overlapping, and
`end_ms <= source.duration_ms`. Adjacent, zero-length, and extremely short
segments are valid and are not retimed. Word-level timing is outside V1.

Segment text normalization is exact:

1. replace CRLF with LF;
2. replace remaining CR with LF;
3. trim only space, tab, LF, form feed, and vertical tab from the two outer ends;
4. preserve all internal characters and line breaks.

Text empty after these steps is invalid. An empty transcript is represented by
an empty `segments` array, not an empty segment.

## Deterministic projections

Renderers consume the validated canonical segment order.

TXT joins segment text with one LF and adds one final LF when at least one
segment exists. It returns zero bytes for an empty transcript. Internal segment
line breaks remain unchanged.

SRT maps each segment directly to one cue. Cue numbers are 1-based. Timestamps
use `HH:MM:SS,mmm`, with unbounded hours padded to at least two digits. Start and
end milliseconds are preserved exactly, including zero-length cues. Each cue is:

```text
<cue number> LF
<start> " --> " <end> LF
<normalized segment text> LF
```

One additional LF separates adjacent cues. A nonempty file ends in exactly one
LF after the final text line; an empty transcript renders zero bytes. Renderers
perform no linguistic splitting, line wrapping, merging, or retiming.

For the result example, the projections are:

```text
The Jacobian is evaluated here.
Then compute the Hessian.
```

```srt
1
00:00:00,000 --> 00:00:02,500
The Jacobian is evaluated here.

2
00:00:02,500 --> 00:00:05,000
Then compute the Hessian.
```

## Current whisper.cpp boundary

The production CLI's `--output-json` object contains `result.language` and a
`transcription` array. For every entry, the adapter requires integer
`offsets.from`, integer `offsets.to`, and `text`. It maps those to `start_ms`,
`end_ms`, and normalized `text`, assigning zero-based indexes in array order.
Whisper display timestamps, model data, params, system information, and all
other engine-specific fields are ignored by the canonical contract. Missing
required timing or text is an error. An empty `transcription` array produces a
valid completed result with no segments.
