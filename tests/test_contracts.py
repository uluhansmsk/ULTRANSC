from __future__ import annotations

import unittest

from ultransc.contracts import (
    ContractError,
    EngineIdentity,
    ProcessingMetrics,
    ResultSource,
    SourceDescription,
    TranscriptSegment,
    TranscriptionJob,
    TranscriptionResult,
    new_job_id,
)


JOB_ID = "01a10bef-6200-7ca2-abea-5c51abf0f30a"


def minimal_job(**overrides: object) -> TranscriptionJob:
    values = {
        "job_id": JOB_ID,
        "created_at": "2026-10-05T08:00:00Z",
        "language": "en",
        "source": SourceDescription(origin="ipad_files", file="source.m4a"),
    }
    values.update(overrides)
    return TranscriptionJob(**values)


def result_with(*segments: TranscriptSegment, duration_ms: int = 20_000) -> TranscriptionResult:
    return TranscriptionResult(
        job_id=JOB_ID,
        language="en-US",
        engine=EngineIdentity(id="test-engine", version="1.0"),
        source=ResultSource(file="source.m4a", duration_ms=duration_ms),
        segments=segments,
        metrics=ProcessingMetrics(
            started_at="2026-10-05T08:01:00Z",
            completed_at="2026-10-05T08:02:00Z",
            processing_ms=60_000,
        ),
    )


class JobContractTests(unittest.TestCase):
    def test_minimal_generic_job_round_trips(self) -> None:
        job = minimal_job()
        self.assertEqual(TranscriptionJob.from_json(job.to_json()), job)
        self.assertNotIn("metadata", job.to_dict())
        self.assertNotIn("vocabulary", job.to_dict())

    def test_ipad_originated_job_is_independently_valid(self) -> None:
        job = minimal_job(
            source=SourceDescription(
                origin="ipad_recorder",
                file="lecture.m4a",
                bytes=12345,
                sha256="a" * 64,
                recorded_at="2026-10-05T07:55:00+02:00",
            ),
            metadata={"course": "Elettromagnetismo", "room": "Aula β"},
            vocabulary=("Kirchhoff", "Tellegen", "∇ × E"),
        )
        self.assertEqual(job.source.origin, "ipad_recorder")
        self.assertEqual(job.metadata["room"], "Aula β")
        job.source.require_transport_integrity()

    def test_mac_originated_job_is_valid(self) -> None:
        job = minimal_job(
            source=SourceDescription(origin="mac_queue", file="lecture.wav", original_filename="Lecture 07.wav"),
            engine="whisper.cpp",
        )
        self.assertEqual(job.engine, "whisper.cpp")

    def test_open_origin_vocabulary_does_not_require_enum_change(self) -> None:
        job = minimal_job(source=SourceDescription(origin="future_producer", file="audio.aac"))
        self.assertEqual(job.source.origin, "future_producer")

    def test_invalid_schema_and_version_are_rejected(self) -> None:
        data = minimal_job().to_dict()
        data["schema"] = "somebody.else"
        with self.assertRaisesRegex(ContractError, "unsupported job schema"):
            TranscriptionJob.from_dict(data)
        data = minimal_job().to_dict()
        data["version"] = 2
        with self.assertRaisesRegex(ContractError, "unsupported ultransc.job version"):
            TranscriptionJob.from_dict(data)

    def test_invalid_id_is_rejected(self) -> None:
        with self.assertRaisesRegex(ContractError, "UUIDv7"):
            minimal_job(job_id="2026-10-05_ECT_L07")
        with self.assertRaisesRegex(ContractError, "UUIDv7"):
            minimal_job(job_id="550e8400-e29b-41d4-a716-446655440000")

    def test_uuid7_generation_sets_version_and_variant(self) -> None:
        first = new_job_id(1_791_201_600_000)
        second = new_job_id(1_791_201_600_001)
        self.assertEqual(first[14], "7")
        self.assertIn(first[19], "89ab")
        self.assertLess(first, second)
        minimal_job(job_id=first)

    def test_unsafe_bundle_names_are_rejected(self) -> None:
        for name in ("/tmp/audio.m4a", "../audio.m4a", "folder/audio.m4a", "folder\\audio.m4a"):
            with self.subTest(name=name):
                with self.assertRaisesRegex(ContractError, "safe relative"):
                    SourceDescription(origin="ipad_files", file=name)

    def test_transport_integrity_is_optional_until_publish(self) -> None:
        source = SourceDescription(origin="ipad_recorder", file="recording.m4a")
        with self.assertRaisesRegex(ContractError, "transport-ready"):
            source.require_transport_integrity()

    def test_unicode_and_extensible_metadata_round_trip(self) -> None:
        job = minimal_job(metadata={"course": "Analisi Matematica II", "teacher": "Öğretmen", "nested": {"n": 2}})
        decoded = TranscriptionJob.from_json(job.to_json())
        self.assertEqual(decoded.metadata, job.metadata)


class SegmentAndResultTests(unittest.TestCase):
    def test_monotonic_adjacent_and_zero_length_segments_are_valid(self) -> None:
        result = result_with(
            TranscriptSegment(0, 0, 0, "Marker"),
            TranscriptSegment(1, 0, 1, "A"),
            TranscriptSegment(2, 1, 5000, "B", confidence=0.75),
        )
        self.assertEqual(len(result.segments), 3)

    def test_overlapping_segments_are_rejected(self) -> None:
        with self.assertRaisesRegex(ContractError, "must not overlap"):
            result_with(
                TranscriptSegment(0, 0, 2000, "First"),
                TranscriptSegment(1, 1999, 3000, "Second"),
            )

    def test_negative_and_reversed_times_are_rejected(self) -> None:
        with self.assertRaisesRegex(ContractError, "non-negative"):
            TranscriptSegment(0, -1, 10, "No")
        with self.assertRaisesRegex(ContractError, "greater than or equal"):
            TranscriptSegment(0, 11, 10, "No")

    def test_text_normalizes_newlines_and_boundaries_only(self) -> None:
        segment = TranscriptSegment(0, 0, 1, " \tα\r\n  β\r\n ")
        self.assertEqual(segment.text, "α\n  β")
        with self.assertRaisesRegex(ContractError, "useful text"):
            TranscriptSegment(0, 0, 1, " \r\n\t")

    def test_empty_transcript_is_valid(self) -> None:
        result = result_with()
        self.assertEqual(result.segments, ())
        self.assertEqual(TranscriptionResult.from_json(result.to_json()), result)

    def test_segment_may_use_long_recording_timestamps(self) -> None:
        result = result_with(TranscriptSegment(0, 10_800_001, 10_800_999, "After three hours"), duration_ms=10_801_000)
        self.assertEqual(result.segments[0].start_ms, 10_800_001)

    def test_result_rejects_wrong_schema_version_and_noncontiguous_indexes(self) -> None:
        data = result_with().to_dict()
        data["schema"] = "ultransc.job"
        with self.assertRaisesRegex(ContractError, "unsupported result schema"):
            TranscriptionResult.from_dict(data)
        data = result_with().to_dict()
        data["version"] = 99
        with self.assertRaisesRegex(ContractError, "unsupported ultransc.result version"):
            TranscriptionResult.from_dict(data)
        with self.assertRaisesRegex(ContractError, "contiguous"):
            result_with(TranscriptSegment(1, 0, 1, "Wrong index"))


if __name__ == "__main__":
    unittest.main()
