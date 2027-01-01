import Foundation

enum RecordingBackend: String, Codable, Sendable {
    case stableAudioRecorder = "av_audio_recorder"
    case fragmentedAssetWriter = "fragmented_asset_writer_experimental"
}

enum RecordingHealthStatus: String, Codable, Sendable {
    case healthy, warning, critical
}

struct RecordingHealthSnapshot: Equatable, Sendable {
    var status: RecordingHealthStatus = .healthy
    var checkedAt: Date?
    var fileExists = false
    var fileBytes: Int64 = 0
    var availableCapacityBytes: Int64?
    var fileIsGrowing = true
    var audioSessionActive = false
    var route = "Unknown input"
    var message: String?
}

struct RecordingHealthPolicy: Equatable, Sendable {
    static let standard = RecordingHealthPolicy(
        warningCapacityBytes: 1_000_000_000,
        criticalCapacityBytes: 250_000_000,
        stalledWriteInterval: 30
    )

    let warningCapacityBytes: Int64
    let criticalCapacityBytes: Int64
    let stalledWriteInterval: TimeInterval

    func storageStatus(availableBytes: Int64?) -> RecordingHealthStatus {
        guard let availableBytes else { return .healthy }
        if availableBytes <= criticalCapacityBytes { return .critical }
        if availableBytes <= warningCapacityBytes { return .warning }
        return .healthy
    }

    func canStart(availableBytes: Int64?) -> Bool {
        storageStatus(availableBytes: availableBytes) != .critical
    }

    func health(
        now: Date,
        fileExists: Bool,
        fileBytes: Int64,
        availableBytes: Int64?,
        lastGrowthAt: Date,
        expectsGrowth: Bool,
        audioSessionActive: Bool,
        route: String
    ) -> RecordingHealthSnapshot {
        var status = storageStatus(availableBytes: availableBytes)
        var message: String?
        let growing = !expectsGrowth || now.timeIntervalSince(lastGrowthAt) < stalledWriteInterval

        if !fileExists {
            status = .critical
            message = "The recording file is missing. Stop recording and preserve the session details."
        } else if expectsGrowth && !growing {
            status = .critical
            message = "The recording file has stopped growing. Stop soon to preserve the audio already written."
        } else if status == .critical {
            message = "Storage is critically low. ULTRANSC will stop and finalize this recording."
        } else if status == .warning {
            message = "Storage is running low. Stop soon if space cannot be freed safely."
        } else if !audioSessionActive {
            status = .warning
            message = "The recorder no longer reports an active capture session."
        }

        return RecordingHealthSnapshot(
            status: status,
            checkedAt: now,
            fileExists: fileExists,
            fileBytes: fileBytes,
            availableCapacityBytes: availableBytes,
            fileIsGrowing: growing,
            audioSessionActive: audioSessionActive,
            route: route,
            message: message
        )
    }
}

enum RecordingCapacity {
    static func importantUsageBytes(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]) else { return nil }
        return resolved(
            importantUsageBytes: values.volumeAvailableCapacityForImportantUsage,
            generalAvailableBytes: values.volumeAvailableCapacity.map(Int64.init)
        )
    }

    static func resolved(importantUsageBytes: Int64?, generalAvailableBytes: Int64?) -> Int64? {
        // APFS can legitimately report zero for the "important usage" budget
        // while still reporting usable free capacity. Treat zero as unavailable,
        // not as proof that the volume has no writable bytes.
        if let importantUsageBytes, importantUsageBytes > 0 { return importantUsageBytes }
        if let generalAvailableBytes, generalAvailableBytes >= 0 { return generalAvailableBytes }
        return nil
    }
}
