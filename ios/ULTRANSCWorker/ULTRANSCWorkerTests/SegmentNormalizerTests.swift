import Testing
@testable import ULTRANSCContract

struct SegmentNormalizerTests {
    @Test func orderedAdjacentSegmentsAndTechnicalUnicode() throws {
        let segments = try SegmentNormalizer.normalize([
            TimedText(startSeconds: 0, endSeconds: 1, text: " Jacobian and Hessian "),
            TimedText(startSeconds: 1, endSeconds: 2, text: "Kirchhoff, Tellegen, ∇ × E"),
        ], sourceDurationMs: 2_000)
        #expect(segments.map(\.index) == [0, 1])
        #expect(segments[1].startMs == segments[0].endMs)
        #expect(segments[1].text == "Kirchhoff, Tellegen, ∇ × E")
    }

    @Test func roundingAndSmallOverlapAreNormalizedDeterministically() throws {
        let segments = try SegmentNormalizer.normalize([
            TimedText(startSeconds: 0, endSeconds: 2.0004, text: "First"),
            TimedText(startSeconds: 1.9994, endSeconds: 2.5006, text: "Second"),
        ], sourceDurationMs: 3_000)
        #expect(segments[0].endMs == 2_000)
        #expect(segments[1].startMs == 2_000)
        #expect(segments[1].endMs == 2_501)
    }

    @Test func materialOverlapIsRejectedInsteadOfFabricatingTiming() {
        #expect(throws: ULTRANSCContractError.self) {
            try SegmentNormalizer.normalize([
                TimedText(startSeconds: 0, endSeconds: 3, text: "First"),
                TimedText(startSeconds: 1, endSeconds: 2, text: "Contained"),
            ], sourceDurationMs: 4_000)
        }
    }

    @Test func zeroLengthAndEmptyAppleResults() throws {
        let segments = try SegmentNormalizer.normalize([
            TimedText(startSeconds: 1, endSeconds: 1, text: " Marker "),
            TimedText(startSeconds: 1, endSeconds: 1.1, text: "\r\n\t"),
        ], sourceDurationMs: 1_100)
        #expect(segments == [TranscriptSegment(index: 0, startMs: 1_000, endMs: 1_000, text: "Marker", confidence: nil)])
    }

    @Test func invalidNegativeTimingIsRejected() {
        #expect(throws: ULTRANSCContractError.self) {
            try SegmentNormalizer.normalize([TimedText(startSeconds: -0.1, endSeconds: 1, text: "Invalid")], sourceDurationMs: 1_000)
        }
    }

    @Test func punctuationOnlyNoiseIsRemovedWithoutClosingGaps() throws {
        let segments = try SegmentNormalizer.normalize([
            TimedText(startSeconds: 0, endSeconds: 1, text: "."),
            TimedText(startSeconds: 1, endSeconds: 2, text: "..."),
            TimedText(startSeconds: 2, endSeconds: 3, text: "???"),
            TimedText(startSeconds: 4, endSeconds: 5, text: "X"),
            TimedText(startSeconds: 5, endSeconds: 6, text: "3"),
            TimedText(startSeconds: 6, endSeconds: 7, text: "R^n"),
            TimedText(startSeconds: 7, endSeconds: 8, text: "No."),
            TimedText(startSeconds: 8, endSeconds: 9, text: "Yes."),
            TimedText(startSeconds: 9, endSeconds: 10, text: "λ"),
        ], sourceDurationMs: 10_000)
        #expect(segments.map(\.text) == ["X", "3", "R^n", "No.", "Yes.", "λ"])
        #expect(segments.first?.startMs == 4_000)
    }
}
