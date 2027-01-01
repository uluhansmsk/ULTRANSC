import Foundation

enum TranscriptNavigation {
    static func seekSeconds(for segment: TranscriptSegment) -> TimeInterval {
        Double(segment.startMs) / 1_000
    }

    static func activeSegmentIndex(at positionSeconds: TimeInterval, segments: [TranscriptSegment]) -> Int? {
        guard positionSeconds.isFinite, positionSeconds >= 0, !segments.isEmpty else { return nil }
        let milliseconds = Int((positionSeconds * 1_000).rounded(.down))
        var low = 0
        var high = segments.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let segment = segments[middle]
            if milliseconds < segment.startMs { high = middle - 1 }
            else if milliseconds > segment.endMs { low = middle + 1 }
            else { return middle }
        }
        return nil
    }
}
