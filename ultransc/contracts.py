"""Versioned, producer- and engine-neutral ULTRANSC contracts."""

from __future__ import annotations

import json
import re
import secrets
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any, Dict, Mapping, Optional, Sequence, Tuple, Union


JOB_SCHEMA = "ultransc.job"
RESULT_SCHEMA = "ultransc.result"
CONTRACT_VERSION = 1

_TOKEN_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
_LANGUAGE_RE = re.compile(r"^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8})*$")
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_TRIM_CHARS = " \t\n\f\v"


class ContractError(ValueError):
    """Raised when serialized data does not satisfy a ULTRANSC contract."""


def new_job_id(timestamp_ms: Optional[int] = None) -> str:
    """Return an RFC 9562 UUIDv7 without requiring a third-party package."""
    if timestamp_ms is None:
        timestamp_ms = time.time_ns() // 1_000_000
    if isinstance(timestamp_ms, bool) or not isinstance(timestamp_ms, int):
        raise ContractError("UUIDv7 timestamp_ms must be an integer")
    if not 0 <= timestamp_ms < (1 << 48):
        raise ContractError("UUIDv7 timestamp_ms is outside the 48-bit range")
    value = (
        (timestamp_ms << 80)
        | (0x7 << 76)
        | (secrets.randbits(12) << 64)
        | (0b10 << 62)
        | secrets.randbits(62)
    )
    return str(uuid.UUID(int=value))


def normalize_segment_text(text: str) -> str:
    """Apply the exact V1 text normalization used by contracts and renderers."""
    if not isinstance(text, str):
        raise ContractError("segment text must be a string")
    return text.replace("\r\n", "\n").replace("\r", "\n").strip(_TRIM_CHARS)


def _validate_uuid7(value: Any, field_name: str = "job_id") -> str:
    if not isinstance(value, str):
        raise ContractError(f"{field_name} must be a canonical UUIDv7 string")
    try:
        parsed = uuid.UUID(value)
    except (ValueError, AttributeError) as exc:
        raise ContractError(f"{field_name} must be a canonical UUIDv7 string") from exc
    version = (parsed.int >> 76) & 0xF
    variant = (parsed.int >> 62) & 0b11
    if str(parsed) != value or version != 7 or variant != 0b10:
        raise ContractError(f"{field_name} must be a canonical UUIDv7 string")
    return value


def _validate_timestamp(value: Any, field_name: str) -> str:
    if not isinstance(value, str):
        raise ContractError(f"{field_name} must be an RFC 3339 timestamp")
    candidate = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        parsed = datetime.fromisoformat(candidate)
    except ValueError as exc:
        raise ContractError(f"{field_name} must be an RFC 3339 timestamp") from exc
    if "T" not in value or parsed.tzinfo is None or parsed.utcoffset() is None:
        raise ContractError(f"{field_name} must include a date, time, and UTC offset")
    return value


def _validate_token(value: Any, field_name: str) -> str:
    if not isinstance(value, str) or not _TOKEN_RE.fullmatch(value):
        raise ContractError(f"{field_name} must be a nonempty portable identifier")
    return value


def _validate_language(value: Any) -> str:
    if not isinstance(value, str) or not _LANGUAGE_RE.fullmatch(value):
        raise ContractError("language must be a BCP 47-style language tag")
    return value


def _validate_relative_file(value: Any, field_name: str) -> str:
    if not isinstance(value, str) or not value:
        raise ContractError(f"{field_name} must be a nonempty relative file name")
    if value in {".", ".."} or "/" in value or "\\" in value or "\x00" in value:
        raise ContractError(f"{field_name} must be a single safe relative file name")
    return value


def _validate_nonnegative_int(value: Any, field_name: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise ContractError(f"{field_name} must be a non-negative integer")
    return value


def _json_object(value: Any, field_name: str) -> Dict[str, Any]:
    if not isinstance(value, Mapping):
        raise ContractError(f"{field_name} must be a JSON object")
    try:
        encoded = json.dumps(dict(value), ensure_ascii=False, allow_nan=False)
        copied = json.loads(encoded)
    except (TypeError, ValueError) as exc:
        raise ContractError(f"{field_name} must contain only finite JSON values") from exc
    return copied


def _expect_keys(data: Mapping[str, Any], required: Sequence[str], optional: Sequence[str], context: str) -> None:
    missing = sorted(set(required) - set(data))
    unknown = sorted(set(data) - set(required) - set(optional))
    if missing:
        raise ContractError(f"{context} is missing required field(s): {', '.join(missing)}")
    if unknown:
        raise ContractError(f"{context} has unsupported field(s): {', '.join(unknown)}")


def _load_json(value: Union[str, bytes, bytearray, Mapping[str, Any]], context: str) -> Mapping[str, Any]:
    if isinstance(value, Mapping):
        return value
    try:
        loaded = json.loads(value)
    except (json.JSONDecodeError, TypeError, UnicodeDecodeError) as exc:
        raise ContractError(f"malformed {context} JSON") from exc
    if not isinstance(loaded, Mapping):
        raise ContractError(f"{context} JSON must contain an object")
    return loaded


@dataclass(frozen=True)
class SourceDescription:
    origin: str
    file: str
    original_filename: Optional[str] = None
    bytes: Optional[int] = None
    sha256: Optional[str] = None
    recorded_at: Optional[str] = None

    def __post_init__(self) -> None:
        object.__setattr__(self, "origin", _validate_token(self.origin, "source.origin"))
        object.__setattr__(self, "file", _validate_relative_file(self.file, "source.file"))
        if self.original_filename is not None:
            object.__setattr__(
                self,
                "original_filename",
                _validate_relative_file(self.original_filename, "source.original_filename"),
            )
        if self.bytes is not None:
            object.__setattr__(self, "bytes", _validate_nonnegative_int(self.bytes, "source.bytes"))
        if self.sha256 is not None and (not isinstance(self.sha256, str) or not _SHA256_RE.fullmatch(self.sha256)):
            raise ContractError("source.sha256 must be 64 lowercase hexadecimal characters")
        if self.recorded_at is not None:
            object.__setattr__(self, "recorded_at", _validate_timestamp(self.recorded_at, "source.recorded_at"))

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "SourceDescription":
        _expect_keys(data, ("origin", "file"), ("original_filename", "bytes", "sha256", "recorded_at"), "source")
        return cls(**dict(data))

    def to_dict(self) -> Dict[str, Any]:
        data: Dict[str, Any] = {"origin": self.origin, "file": self.file}
        for name in ("original_filename", "bytes", "sha256", "recorded_at"):
            value = getattr(self, name)
            if value is not None:
                data[name] = value
        return data

    def require_transport_integrity(self) -> None:
        if self.bytes is None or self.sha256 is None:
            raise ContractError("transport-ready source requires both bytes and sha256")


@dataclass(frozen=True)
class TranscriptionJob:
    job_id: str
    created_at: str
    language: str
    source: SourceDescription
    engine: str = "auto"
    metadata: Mapping[str, Any] = field(default_factory=dict)
    vocabulary: Tuple[str, ...] = ()
    schema: str = JOB_SCHEMA
    version: int = CONTRACT_VERSION

    def __post_init__(self) -> None:
        if self.schema != JOB_SCHEMA:
            raise ContractError(f"unsupported job schema: {self.schema!r}")
        if isinstance(self.version, bool) or self.version != CONTRACT_VERSION:
            raise ContractError(f"unsupported {JOB_SCHEMA} version: {self.version!r}")
        object.__setattr__(self, "job_id", _validate_uuid7(self.job_id))
        object.__setattr__(self, "created_at", _validate_timestamp(self.created_at, "created_at"))
        object.__setattr__(self, "language", _validate_language(self.language))
        object.__setattr__(self, "engine", _validate_token(self.engine, "engine"))
        if not isinstance(self.source, SourceDescription):
            raise ContractError("source must be a SourceDescription")
        object.__setattr__(self, "metadata", _json_object(self.metadata, "metadata"))
        if isinstance(self.vocabulary, (str, bytes)) or not isinstance(self.vocabulary, Sequence):
            raise ContractError("vocabulary must be an array of strings")
        normalized = []
        for item in self.vocabulary:
            if not isinstance(item, str):
                raise ContractError("vocabulary entries must be strings")
            item = item.strip(_TRIM_CHARS)
            if not item:
                raise ContractError("vocabulary entries must not be empty")
            normalized.append(item)
        object.__setattr__(self, "vocabulary", tuple(normalized))

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "TranscriptionJob":
        _expect_keys(
            data,
            ("schema", "version", "job_id", "created_at", "language", "engine", "source"),
            ("metadata", "vocabulary"),
            "job",
        )
        source = data["source"]
        if not isinstance(source, Mapping):
            raise ContractError("source must be a JSON object")
        return cls(
            schema=data["schema"],
            version=data["version"],
            job_id=data["job_id"],
            created_at=data["created_at"],
            language=data["language"],
            engine=data["engine"],
            source=SourceDescription.from_dict(source),
            metadata=data.get("metadata", {}),
            vocabulary=data.get("vocabulary", ()),
        )

    @classmethod
    def from_json(cls, value: Union[str, bytes, bytearray, Mapping[str, Any]]) -> "TranscriptionJob":
        return cls.from_dict(_load_json(value, "job"))

    def to_dict(self) -> Dict[str, Any]:
        data: Dict[str, Any] = {
            "schema": self.schema,
            "version": self.version,
            "job_id": self.job_id,
            "created_at": self.created_at,
            "language": self.language,
            "engine": self.engine,
            "source": self.source.to_dict(),
        }
        if self.metadata:
            data["metadata"] = _json_object(self.metadata, "metadata")
        if self.vocabulary:
            data["vocabulary"] = list(self.vocabulary)
        return data

    def to_json(self) -> str:
        return json.dumps(self.to_dict(), ensure_ascii=False, indent=2) + "\n"


@dataclass(frozen=True)
class TranscriptSegment:
    index: int
    start_ms: int
    end_ms: int
    text: str
    confidence: Optional[float] = None

    def __post_init__(self) -> None:
        object.__setattr__(self, "index", _validate_nonnegative_int(self.index, "segment.index"))
        object.__setattr__(self, "start_ms", _validate_nonnegative_int(self.start_ms, "segment.start_ms"))
        object.__setattr__(self, "end_ms", _validate_nonnegative_int(self.end_ms, "segment.end_ms"))
        if self.end_ms < self.start_ms:
            raise ContractError("segment.end_ms must be greater than or equal to start_ms")
        text = normalize_segment_text(self.text)
        if not text:
            raise ContractError("segment.text must contain useful text after V1 normalization")
        object.__setattr__(self, "text", text)
        if self.confidence is not None:
            if isinstance(self.confidence, bool) or not isinstance(self.confidence, (int, float)):
                raise ContractError("segment.confidence must be a number from 0 through 1")
            confidence = float(self.confidence)
            if not 0.0 <= confidence <= 1.0:
                raise ContractError("segment.confidence must be a number from 0 through 1")
            object.__setattr__(self, "confidence", confidence)

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "TranscriptSegment":
        _expect_keys(data, ("index", "start_ms", "end_ms", "text"), ("confidence",), "segment")
        return cls(**dict(data))

    def to_dict(self) -> Dict[str, Any]:
        data: Dict[str, Any] = {
            "index": self.index,
            "start_ms": self.start_ms,
            "end_ms": self.end_ms,
            "text": self.text,
        }
        if self.confidence is not None:
            data["confidence"] = self.confidence
        return data


@dataclass(frozen=True)
class EngineIdentity:
    id: str
    version: Optional[str] = None

    def __post_init__(self) -> None:
        object.__setattr__(self, "id", _validate_token(self.id, "engine.id"))
        if self.version is not None and (not isinstance(self.version, str) or not self.version.strip(_TRIM_CHARS)):
            raise ContractError("engine.version must be a nonempty string")

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "EngineIdentity":
        _expect_keys(data, ("id",), ("version",), "engine")
        return cls(**dict(data))

    def to_dict(self) -> Dict[str, Any]:
        data = {"id": self.id}
        if self.version is not None:
            data["version"] = self.version
        return data


@dataclass(frozen=True)
class ResultSource:
    file: str
    duration_ms: int
    bytes: Optional[int] = None
    sha256: Optional[str] = None

    def __post_init__(self) -> None:
        object.__setattr__(self, "file", _validate_relative_file(self.file, "source.file"))
        object.__setattr__(self, "duration_ms", _validate_nonnegative_int(self.duration_ms, "source.duration_ms"))
        if self.bytes is not None:
            object.__setattr__(self, "bytes", _validate_nonnegative_int(self.bytes, "source.bytes"))
        if self.sha256 is not None and (not isinstance(self.sha256, str) or not _SHA256_RE.fullmatch(self.sha256)):
            raise ContractError("source.sha256 must be 64 lowercase hexadecimal characters")

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "ResultSource":
        _expect_keys(data, ("file", "duration_ms"), ("bytes", "sha256"), "source")
        return cls(**dict(data))

    def to_dict(self) -> Dict[str, Any]:
        data: Dict[str, Any] = {"file": self.file, "duration_ms": self.duration_ms}
        if self.bytes is not None:
            data["bytes"] = self.bytes
        if self.sha256 is not None:
            data["sha256"] = self.sha256
        return data


@dataclass(frozen=True)
class ProcessingMetrics:
    started_at: str
    completed_at: str
    processing_ms: int

    def __post_init__(self) -> None:
        object.__setattr__(self, "started_at", _validate_timestamp(self.started_at, "metrics.started_at"))
        object.__setattr__(self, "completed_at", _validate_timestamp(self.completed_at, "metrics.completed_at"))
        object.__setattr__(
            self,
            "processing_ms",
            _validate_nonnegative_int(self.processing_ms, "metrics.processing_ms"),
        )
        start = datetime.fromisoformat(self.started_at.replace("Z", "+00:00"))
        end = datetime.fromisoformat(self.completed_at.replace("Z", "+00:00"))
        if end < start:
            raise ContractError("metrics.completed_at must not precede metrics.started_at")

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "ProcessingMetrics":
        _expect_keys(data, ("started_at", "completed_at", "processing_ms"), (), "metrics")
        return cls(**dict(data))

    def to_dict(self) -> Dict[str, Any]:
        return {
            "started_at": self.started_at,
            "completed_at": self.completed_at,
            "processing_ms": self.processing_ms,
        }


@dataclass(frozen=True)
class TranscriptionResult:
    job_id: str
    language: str
    engine: EngineIdentity
    source: ResultSource
    segments: Tuple[TranscriptSegment, ...]
    metrics: ProcessingMetrics
    status: str = "completed"
    schema: str = RESULT_SCHEMA
    version: int = CONTRACT_VERSION

    def __post_init__(self) -> None:
        if self.schema != RESULT_SCHEMA:
            raise ContractError(f"unsupported result schema: {self.schema!r}")
        if isinstance(self.version, bool) or self.version != CONTRACT_VERSION:
            raise ContractError(f"unsupported {RESULT_SCHEMA} version: {self.version!r}")
        object.__setattr__(self, "job_id", _validate_uuid7(self.job_id))
        object.__setattr__(self, "language", _validate_language(self.language))
        if self.status != "completed":
            raise ContractError("ultransc.result V1 status must be 'completed'")
        if not isinstance(self.engine, EngineIdentity):
            raise ContractError("engine must be an EngineIdentity")
        if not isinstance(self.source, ResultSource):
            raise ContractError("source must be a ResultSource")
        if not isinstance(self.metrics, ProcessingMetrics):
            raise ContractError("metrics must be ProcessingMetrics")
        if isinstance(self.segments, (str, bytes)) or not isinstance(self.segments, Sequence):
            raise ContractError("segments must be an array")
        segments = tuple(self.segments)
        previous_end = 0
        for expected_index, segment in enumerate(segments):
            if not isinstance(segment, TranscriptSegment):
                raise ContractError("segments must contain TranscriptSegment values")
            if segment.index != expected_index:
                raise ContractError("segment indexes must be contiguous and start at zero")
            if expected_index and segment.start_ms < previous_end:
                raise ContractError("segments must be ordered and must not overlap")
            if segment.end_ms > self.source.duration_ms:
                raise ContractError("segment end_ms must not exceed source.duration_ms")
            previous_end = segment.end_ms
        object.__setattr__(self, "segments", segments)

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "TranscriptionResult":
        _expect_keys(
            data,
            ("schema", "version", "job_id", "status", "language", "engine", "source", "segments", "metrics"),
            (),
            "result",
        )
        for name in ("engine", "source", "metrics"):
            if not isinstance(data[name], Mapping):
                raise ContractError(f"{name} must be a JSON object")
        if not isinstance(data["segments"], list):
            raise ContractError("segments must be a JSON array")
        segment_values = []
        for index, item in enumerate(data["segments"]):
            if not isinstance(item, Mapping):
                raise ContractError(f"segments[{index}] must be a JSON object")
            segment_values.append(TranscriptSegment.from_dict(item))
        return cls(
            schema=data["schema"],
            version=data["version"],
            job_id=data["job_id"],
            status=data["status"],
            language=data["language"],
            engine=EngineIdentity.from_dict(data["engine"]),
            source=ResultSource.from_dict(data["source"]),
            segments=tuple(segment_values),
            metrics=ProcessingMetrics.from_dict(data["metrics"]),
        )

    @classmethod
    def from_json(cls, value: Union[str, bytes, bytearray, Mapping[str, Any]]) -> "TranscriptionResult":
        return cls.from_dict(_load_json(value, "result"))

    def to_dict(self) -> Dict[str, Any]:
        return {
            "schema": self.schema,
            "version": self.version,
            "job_id": self.job_id,
            "status": self.status,
            "language": self.language,
            "engine": self.engine.to_dict(),
            "source": self.source.to_dict(),
            "segments": [segment.to_dict() for segment in self.segments],
            "metrics": self.metrics.to_dict(),
        }

    def to_json(self) -> str:
        return json.dumps(self.to_dict(), ensure_ascii=False, indent=2) + "\n"
