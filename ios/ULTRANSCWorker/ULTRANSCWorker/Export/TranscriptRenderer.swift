import Foundation

enum TranscriptRenderer {
    static func txt(_ result: TranscriptionResult) -> String {
        guard !result.segments.isEmpty else { return "" }
        return result.segments.map(\.text).joined(separator: "\n") + "\n"
    }

    static func srt(_ result: TranscriptionResult) -> String {
        result.segments.enumerated().map { offset, segment in
            "\(offset + 1)\n\(timestamp(segment.startMs)) --> \(timestamp(segment.endMs))\n\(segment.text)\n"
        }.joined(separator: "\n")
    }

    private static func timestamp(_ milliseconds: Int) -> String {
        let hours = milliseconds / 3_600_000
        let afterHours = milliseconds % 3_600_000
        let minutes = afterHours / 60_000
        let afterMinutes = afterHours % 60_000
        let seconds = afterMinutes / 1_000
        let millis = afterMinutes % 1_000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, millis)
    }
}
