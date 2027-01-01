import Foundation

struct TimedText: Equatable, Sendable {
    let startSeconds: Double
    let endSeconds: Double
    let text: String
}

enum SegmentNormalizer {
    static func normalize(_ input: [TimedText], sourceDurationMs: Int) throws -> [TranscriptSegment] {
        guard sourceDurationMs >= 0 else { throw ULTRANSCContractError.invalid("Source duration is negative") }
        var output: [TranscriptSegment] = []
        var previousEnd = 0

        for item in input {
            guard item.startSeconds.isFinite, item.endSeconds.isFinite,
                  item.startSeconds >= 0, item.endSeconds >= item.startSeconds else {
                throw ULTRANSCContractError.invalid("Apple Speech returned an invalid time range")
            }
            let text = ContractValidation.normalizeText(item.text)
            if text.isEmpty || !containsMeaningfulContent(text) { continue }
            let rawStart = Int((item.startSeconds * 1_000).rounded(.toNearestOrAwayFromZero))
            let rawEnd = Int((item.endSeconds * 1_000).rounded(.toNearestOrAwayFromZero))
            guard rawStart <= sourceDurationMs else {
                throw ULTRANSCContractError.invalid("Apple Speech returned text after the source duration")
            }
            let start = max(rawStart, previousEnd)
            let end = min(rawEnd, sourceDurationMs)
            guard end >= start else {
                throw ULTRANSCContractError.invalid("Apple Speech returned a materially overlapping final result")
            }
            output.append(TranscriptSegment(index: output.count, startMs: start, endMs: end, text: text, confidence: nil))
            previousEnd = end
        }
        return output
    }

    static func containsMeaningfulContent(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }
}
