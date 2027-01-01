from __future__ import annotations

import unittest

from ultransc.contracts import (
    EngineIdentity,
    ProcessingMetrics,
    ResultSource,
    TranscriptSegment,
    TranscriptionResult,
)
from ultransc.formats import render_srt, render_txt


def make_result(*segments: TranscriptSegment, duration_ms: int = 20_000_000) -> TranscriptionResult:
    return TranscriptionResult(
        job_id="01a10bef-6200-7ca2-abea-5c51abf0f30a",
        language="en",
        engine=EngineIdentity("test"),
        source=ResultSource("source.m4a", duration_ms),
        segments=segments,
        metrics=ProcessingMetrics("2026-10-05T08:00:00Z", "2026-10-05T08:00:01Z", 1000),
    )


class FormatTests(unittest.TestCase):
    def test_txt_is_deterministic_and_lf_terminated(self) -> None:
        result = make_result(
            TranscriptSegment(0, 0, 1, "First line"),
            TranscriptSegment(1, 1, 2, "Second\r\nmultiline"),
        )
        expected = "First line\nSecond\nmultiline\n"
        self.assertEqual(render_txt(result), expected)
        self.assertEqual(render_txt(result), expected)

    def test_empty_result_renders_empty_files(self) -> None:
        self.assertEqual(render_txt(make_result()), "")
        self.assertEqual(render_srt(make_result()), "")

    def test_srt_exact_milliseconds_hours_unicode_and_multiline(self) -> None:
        result = make_result(
            TranscriptSegment(0, 3_599_999, 3_600_001, "π and ∇"),
            TranscriptSegment(1, 10_800_001, 10_800_002, "Line one\nLine two"),
            TranscriptSegment(2, 10_800_002, 10_800_002, "Zero length"),
        )
        self.assertEqual(
            render_srt(result),
            "1\n"
            "00:59:59,999 --> 01:00:00,001\n"
            "π and ∇\n"
            "\n"
            "2\n"
            "03:00:00,001 --> 03:00:00,002\n"
            "Line one\n"
            "Line two\n"
            "\n"
            "3\n"
            "03:00:00,002 --> 03:00:00,002\n"
            "Zero length\n",
        )

    def test_srt_uses_canonical_order_and_one_based_cues(self) -> None:
        result = make_result(
            TranscriptSegment(0, 0, 999, "A"),
            TranscriptSegment(1, 999, 1000, "B"),
        )
        self.assertEqual(
            render_srt(result),
            "1\n00:00:00,000 --> 00:00:00,999\nA\n\n"
            "2\n00:00:00,999 --> 00:00:01,000\nB\n",
        )


if __name__ == "__main__":
    unittest.main()
