"""Deterministic projections of canonical ULTRANSC results."""

from __future__ import annotations

from .contracts import TranscriptionResult


def render_txt(result: TranscriptionResult) -> str:
    """Render one canonical segment per line, with a final LF when nonempty."""
    if not result.segments:
        return ""
    return "\n".join(segment.text for segment in result.segments) + "\n"


def _srt_timestamp(milliseconds: int) -> str:
    hours, remainder = divmod(milliseconds, 3_600_000)
    minutes, remainder = divmod(remainder, 60_000)
    seconds, millis = divmod(remainder, 1_000)
    return f"{hours:02d}:{minutes:02d}:{seconds:02d},{millis:03d}"


def render_srt(result: TranscriptionResult) -> str:
    """Render each canonical segment as one SRT cue, without retiming it."""
    cues = []
    for cue_number, segment in enumerate(result.segments, start=1):
        cues.append(
            f"{cue_number}\n"
            f"{_srt_timestamp(segment.start_ms)} --> {_srt_timestamp(segment.end_ms)}\n"
            f"{segment.text}\n"
        )
    return "\n".join(cues)
