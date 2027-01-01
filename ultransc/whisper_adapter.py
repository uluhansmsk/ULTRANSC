"""Adapter from the whisper.cpp JSON emitted by the current ULTRANSC runtime."""

from __future__ import annotations

import json
from typing import Any, Mapping, Optional, Union

from .contracts import (
    ContractError,
    EngineIdentity,
    ProcessingMetrics,
    ResultSource,
    TranscriptSegment,
    TranscriptionJob,
    TranscriptionResult,
)


def whisper_json_to_result(
    value: Union[str, bytes, bytearray, Mapping[str, Any]],
    *,
    job: TranscriptionJob,
    duration_ms: int,
    started_at: str,
    completed_at: str,
    processing_ms: int,
    engine_version: Optional[str] = None,
) -> TranscriptionResult:
    """Convert current `whisper-cli --output-json` data to a canonical result."""
    if isinstance(value, Mapping):
        raw = value
    else:
        try:
            raw = json.loads(value)
        except (json.JSONDecodeError, TypeError, UnicodeDecodeError) as exc:
            raise ContractError("malformed whisper.cpp JSON") from exc
    if not isinstance(raw, Mapping):
        raise ContractError("whisper.cpp JSON must contain an object")

    transcription = raw.get("transcription")
    if not isinstance(transcription, list):
        raise ContractError("whisper.cpp JSON requires a transcription array")

    result_info = raw.get("result")
    language = None
    if isinstance(result_info, Mapping):
        language = result_info.get("language")
    if language is None:
        language = job.language

    segments = []
    for index, item in enumerate(transcription):
        if not isinstance(item, Mapping):
            raise ContractError(f"whisper.cpp transcription[{index}] must be an object")
        offsets = item.get("offsets")
        if not isinstance(offsets, Mapping) or "from" not in offsets or "to" not in offsets:
            raise ContractError(f"whisper.cpp transcription[{index}] is missing integer offsets.from/to")
        if "text" not in item:
            raise ContractError(f"whisper.cpp transcription[{index}] is missing text")
        segments.append(
            TranscriptSegment(
                index=index,
                start_ms=offsets["from"],
                end_ms=offsets["to"],
                text=item["text"],
            )
        )

    return TranscriptionResult(
        job_id=job.job_id,
        language=language,
        engine=EngineIdentity(id="whisper.cpp", version=engine_version),
        source=ResultSource(
            file=job.source.file,
            duration_ms=duration_ms,
            bytes=job.source.bytes,
            sha256=job.source.sha256,
        ),
        segments=tuple(segments),
        metrics=ProcessingMetrics(
            started_at=started_at,
            completed_at=completed_at,
            processing_ms=processing_ms,
        ),
    )
