# Phase 4.2: Whisper long-form experiments

This phase changes only the experimental `small.en` whisper.cpp path. Canonical
`ultransc.job` V1 and `ultransc.result` V1 are unchanged.

## Experiment matrix

| ID | Previous transcript context | VAD |
|---|---:|---:|
| W0 | on | off |
| W1 | off | off |
| W2 | on | on |
| W3 | off | on |

The application maps “previous transcript context” directly to the inverse of
whisper.cpp v1.9.4's `whisper_full_params.no_context`. The optional static
`initial_prompt` remains independently populated from the selected vocabulary;
turning context carry off does not remove that prompt.

W0 preserves the physically benchmarked Phase 4.1 configuration. It remains
available as evidence, but is not considered a safe long-form default after the
observed repetition collapse. Fast remains the product default; when Whisper is
selected, Engine Lab starts at W1 (context off, VAD off) so the known-broken W0
behavior is never selected implicitly.

## VAD

VAD uses whisper.cpp's integrated `whisper_full` path and its unmodified v1.9.4
defaults:

- threshold: `0.5`
- minimum speech: `250 ms`
- minimum silence: `100 ms`
- maximum speech: unlimited (`FLT_MAX` upstream; encoded as `null`)
- speech padding: `30 ms`
- sample overlap: `0.1 s`

The required managed model is official `ggml-silero-v6.2.0.bin`:

- size: `885098` bytes
- SHA-256: `2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987`

ULTRANSC never silently falls back when VAD is requested. The file must be
present and its size and SHA-256 must verify before audio decoding/inference.
The no-VAD path retains the existing `whisper_full_with_state` implementation;
the VAD path uses `whisper_full`, because v1.9.4 applies its integrated VAD pass
in that wrapper before invoking state-based decoding.

## Repetition diagnostics

Completed Whisper runs receive a noncanonical `quality.json`. Detection text is
lowercased, punctuation is replaced with spaces, and whitespace is collapsed;
the canonical transcript is never modified. The deterministic detector records
word and unique-word counts, lexical diversity, repeated 3–8 word n-grams,
non-overlapping phrase coverage, adjacent identical/similar segment runs, and
coverage end time.

A warning requires conservative runaway evidence: at least 20 non-overlapping
occurrences occupying at least 10% of the transcript, at least 50 occurrences,
eight adjacent identical segments, or twelve adjacent highly similar segments.
A warning is a local run-quality state only. `result.json.status` remains
`completed`, and the original output remains viewable and exportable.

Existing completed Whisper runs without `quality.json` are analyzed when their
run history is loaded; the generated sidecar is idempotent and leaves canonical
files untouched.
