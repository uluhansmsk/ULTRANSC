import AVFoundation
import CryptoKit
import Foundation

struct LegacyImportedSource: Sendable, Equatable {
    let jobID: String
    let localURL: URL
    let bundleFilename: String
    let originalFilename: String
    let byteCount: Int
    let sha256: String
    let durationMs: Int
}

actor LegacySourceImporter {
    private let fileManager = FileManager.default
    private let supportedExtensions = Set(["m4a", "wav", "mp3"])

    func importFile(from externalURL: URL) async throws -> LegacyImportedSource {
        let ext = externalURL.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { throw WorkerError.unsupportedFormat }
        let jobID = try UUIDv7.generate()
        let bundleFilename = "source.\(ext)"
        let root = try applicationSupportRoot().appending(path: "Imports/\(jobID)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appending(path: bundleFilename)

        let hasScope = externalURL.startAccessingSecurityScopedResource()
        defer { if hasScope { externalURL.stopAccessingSecurityScopedResource() } }
        let sourceValues = try externalURL.resourceValues(forKeys: [.fileSizeKey])
        let expectedSize = sourceValues.fileSize ?? 0
        let capacity = RecordingCapacity.importantUsageBytes(at: root) ?? Int64.max
        guard capacity > Int64(expectedSize) + 64 * 1_024 * 1_024 else { throw WorkerError.insufficientStorage }

        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: externalURL, options: [], error: &coordinationError) { readableURL in
            do { try fileManager.copyItem(at: readableURL, to: destination) }
            catch { copyError = error }
        }
        if let error = coordinationError ?? copyError as NSError? {
            if error.domain == NSPOSIXErrorDomain, error.code == ENOSPC { throw WorkerError.insufficientStorage }
            throw WorkerError.unreadableAudio(error.localizedDescription)
        }

        do {
            let byteCount = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let hash = try sha256(of: destination)
            let duration = try await AVURLAsset(url: destination).load(.duration)
            let seconds = duration.seconds
            guard seconds.isFinite, seconds >= 0 else { throw WorkerError.unreadableAudio("Invalid duration") }
            _ = try AVAudioFile(forReading: destination)
            return LegacyImportedSource(
                jobID: jobID,
                localURL: destination,
                bundleFilename: bundleFilename,
                originalFilename: safeOriginalFilename(externalURL.lastPathComponent),
                byteCount: byteCount,
                sha256: hash,
                durationMs: Int((seconds * 1_000).rounded(.toNearestOrAwayFromZero))
            )
        } catch let error as WorkerError {
            throw error
        } catch {
            throw WorkerError.unreadableAudio(error.localizedDescription)
        }
    }

    private func applicationSupportRoot() throws -> URL {
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw WorkerError.unreadableAudio("Application Support is unavailable")
        }
        let root = base.appending(path: "ULTRANSC", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { digest.update(data: data) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func safeOriginalFilename(_ value: String) -> String {
        let cleaned = value.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "_")
        return cleaned == "." || cleaned == ".." || cleaned.isEmpty ? "imported-audio" : cleaned
    }
}
