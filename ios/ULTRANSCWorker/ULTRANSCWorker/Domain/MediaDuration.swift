import AVFoundation
import Foundation

enum MediaDuration {
    static func milliseconds(for url: URL) async throws -> Int {
        let asset = AVURLAsset(
            url: url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let duration = try await asset.load(.duration)
        let seconds = duration.seconds
        guard seconds.isFinite, seconds >= 0 else {
            throw WorkerError.unreadableAudio("Invalid media duration")
        }
        return Int((seconds * 1_000).rounded(.toNearestOrAwayFromZero))
    }

    static func resolved(containerMs: Int, analyzedEndMs: Int) -> Int {
        max(0, max(containerMs, analyzedEndMs))
    }
}
