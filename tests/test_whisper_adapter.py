from __future__ import annotations

import json
import unittest
from pathlib import Path

from ultransc.contracts import ContractError, SourceDescription, TranscriptionJob
from ultransc.whisper_adapter import whisper_json_to_result


FIXTURE = Path(__file__).parent / "fixtures" / "whisper.current.json"


def make_job() -> TranscriptionJob:
    return TranscriptionJob(
        job_id="01a10bef-6200-7ca2-abea-5c51abf0f30a",
        created_at="2026-10-05T08:00:00Z",
        language="en",
        source=SourceDescription(
            origin="mac_queue",
            file="source.wav",
            original_filename="Lecture 07.m4a",
            bytes=42,
            sha256="b" * 64,
        ),
    )


def adapt(value: object):
    return whisper_json_to_result(
        value,
        job=make_job(),
        duration_ms=5000,
        started_at="2026-10-05T08:00:01Z",
        completed_at="2026-10-05T08:00:03Z",
        processing_ms=2000,
        engine_version="1.9.4",
    )


class WhisperAdapterTests(unittest.TestCase):
    def test_current_whisper_cpp_fixture_converts_to_canonical_result(self) -> None:
        result = adapt(FIXTURE.read_text(encoding="utf-8"))
        self.assertEqual(result.job_id, make_job().job_id)
        self.assertEqual(result.language, "en")
        self.assertEqual(result.engine.id, "whisper.cpp")
        self.assertEqual(result.engine.version, "1.9.4")
        self.assertEqual(result.source.sha256, "b" * 64)
        self.assertEqual(result.segments[0].start_ms, 0)
        self.assertEqual(result.segments[0].end_ms, 2500)
        self.assertEqual(result.segments[0].text, "The Jacobian is evaluated here.")
        self.assertNotIn("timestamps", result.to_dict()["segments"][0])

    def test_malformed_json_is_rejected(self) -> None:
        with self.assertRaisesRegex(ContractError, "malformed whisper.cpp JSON"):
            adapt("{not json")

    def test_missing_timestamps_are_rejected(self) -> None:
        raw = json.loads(FIXTURE.read_text(encoding="utf-8"))
        del raw["transcription"][0]["offsets"]
        with self.assertRaisesRegex(ContractError, "missing integer offsets"):
            adapt(raw)

    def test_missing_text_is_rejected(self) -> None:
        raw = json.loads(FIXTURE.read_text(encoding="utf-8"))
        del raw["transcription"][0]["text"]
        with self.assertRaisesRegex(ContractError, "missing text"):
            adapt(raw)

    def test_empty_transcript_is_valid(self) -> None:
        raw = json.loads(FIXTURE.read_text(encoding="utf-8"))
        raw["transcription"] = []
        self.assertEqual(adapt(raw).segments, ())

    def test_adapter_requires_current_transcription_shape(self) -> None:
        with self.assertRaisesRegex(ContractError, "transcription array"):
            adapt({"segments": []})


if __name__ == "__main__":
    unittest.main()
