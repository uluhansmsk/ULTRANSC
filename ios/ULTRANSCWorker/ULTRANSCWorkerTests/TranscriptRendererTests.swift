import Testing
@testable import ULTRANSCContract

struct TranscriptRendererTests {
    @Test func deterministicTXTAndEmptyTranscript() {
        let result = renderResult([
            TranscriptSegment(index: 0, startMs: 0, endMs: 1, text: "First line", confidence: nil),
            TranscriptSegment(index: 1, startMs: 1, endMs: 2, text: "Second\nmultiline", confidence: nil),
        ])
        #expect(TranscriptRenderer.txt(result) == "First line\nSecond\nmultiline\n")
        #expect(TranscriptRenderer.txt(renderResult([])) == "")
        #expect(TranscriptRenderer.srt(renderResult([])) == "")
    }

    @Test func SRTMatchesPythonGoldenForLongUnicodeMultilineTiming() {
        let result = renderResult([
            TranscriptSegment(index: 0, startMs: 3_599_999, endMs: 3_600_001, text: "π and ∇", confidence: nil),
            TranscriptSegment(index: 1, startMs: 10_800_001, endMs: 10_800_002, text: "Line one\nLine two", confidence: nil),
            TranscriptSegment(index: 2, startMs: 10_800_002, endMs: 10_800_002, text: "Zero length", confidence: nil),
        ])
        #expect(TranscriptRenderer.srt(result) == """
        1
        00:59:59,999 --> 01:00:00,001
        π and ∇

        2
        03:00:00,001 --> 03:00:00,002
        Line one
        Line two

        3
        03:00:00,002 --> 03:00:00,002
        Zero length

        """)
    }
}

private func renderResult(_ segments: [TranscriptSegment]) -> TranscriptionResult {
    TranscriptionResult(
        jobID: "01a10bef-6200-7ca2-abea-5c51abf0f30a",
        language: "en",
        engine: EngineIdentity(id: "test", version: nil),
        source: ResultSource(file: "source.m4a", durationMs: 20_000_000, bytes: nil, sha256: nil),
        segments: segments,
        metrics: ProcessingMetrics(startedAt: "2026-10-05T08:00:00Z", completedAt: "2026-10-05T08:00:01Z", processingMs: 1_000)
    )
}
