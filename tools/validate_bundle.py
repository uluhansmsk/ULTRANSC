#!/usr/bin/env python3
"""Validate any ULTRANSC V1 result bundle without producer-specific logic."""

from __future__ import annotations

import argparse
import hashlib
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from ultransc.contracts import ContractError, TranscriptionJob, TranscriptionResult
from ultransc.formats import render_srt, render_txt


def validate_bundle(bundle: Path) -> list[str]:
    required = ("job.json", "result.json", "transcript.txt", "transcript.srt")
    missing = [name for name in required if not (bundle / name).is_file()]
    if missing:
        raise ContractError(f"bundle is missing required file(s): {', '.join(missing)}")

    job = TranscriptionJob.from_json((bundle / "job.json").read_bytes())
    result = TranscriptionResult.from_json((bundle / "result.json").read_bytes())
    if job.job_id != result.job_id:
        raise ContractError("job.json and result.json job_id values differ")
    if job.source.file != result.source.file:
        raise ContractError("job.json and result.json source.file values differ")
    if job.source.bytes != result.source.bytes or job.source.sha256 != result.source.sha256:
        raise ContractError("job.json and result.json source integrity values differ")
    job.source.require_transport_integrity()

    if (bundle / job.source.file).exists():
        source = bundle / job.source.file
        if source.stat().st_size != job.source.bytes:
            raise ContractError("included source byte size does not match job.json")
        digest = hashlib.sha256(source.read_bytes()).hexdigest()
        if digest != job.source.sha256:
            raise ContractError("included source SHA-256 does not match job.json")

    expected_txt = render_txt(result).encode("utf-8")
    expected_srt = render_srt(result).encode("utf-8")
    if (bundle / "transcript.txt").read_bytes() != expected_txt:
        raise ContractError("transcript.txt does not equal the canonical Python projection")
    if (bundle / "transcript.srt").read_bytes() != expected_srt:
        raise ContractError("transcript.srt does not equal the canonical Python projection")

    return [
        f"job: {job.job_id}",
        f"segments: {len(result.segments)}",
        f"source integrity: {job.source.sha256}",
        "TXT projection: byte-for-byte match",
        "SRT projection: byte-for-byte match",
    ]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    args = parser.parse_args()
    try:
        messages = validate_bundle(args.bundle.resolve())
    except (ContractError, OSError, UnicodeError) as exc:
        parser.exit(1, f"FAIL: {exc}\n")
    for message in messages:
        print(f"PASS: {message}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
