import AVFoundation
import CryptoKit
import Foundation

struct SourceIntakeOptions: Sendable, Equatable {
    let origin: ManagedSourceOrigin
    let originalFilename: String
    let recordedAt: String?
    let title: String?
    let contextID: String?
    let consumeOriginal: Bool
    let securityScoped: Bool

    static func files(url: URL) -> Self {
        .init(
            origin: .ipadFiles, originalFilename: url.lastPathComponent,
            recordedAt: nil, title: nil, contextID: nil,
            consumeOriginal: false, securityScoped: true
        )
    }
}

actor ManagedSourceImporter {
    private let fileManager: FileManager
    private let rootOverride: URL?
    private let supportedExtensions = Set(["m4a", "wav", "mp3"])

    init(root: URL? = nil, fileManager: FileManager = .default) {
        rootOverride = root
        self.fileManager = fileManager
    }

    func importFile(
        from externalURL: URL, language: String,
        progress: (@Sendable (IntakeRecord) -> Void)? = nil
    ) async throws -> ImportedSource {
        try await ingest(url: externalURL, language: language, options: .files(url: externalURL), progress: progress)
    }

    func adoptRecording(
        at url: URL, language: String, startedAt: String,
        title: String?, contextID: String?
    ) async throws -> ImportedSource {
        try await ingest(
            url: url, language: language,
            options: SourceIntakeOptions(
                origin: .ipadRecorder, originalFilename: url.lastPathComponent,
                recordedAt: startedAt, title: title, contextID: contextID,
                consumeOriginal: true, securityScoped: false
            ), progress: nil
        )
    }

    func adoptPendingImport(
        at url: URL, descriptor: PendingImportDescriptor, language: String
    ) async throws -> ImportedSource {
        try await ingest(
            url: url, language: language,
            options: SourceIntakeOptions(
                origin: .ipadShare, originalFilename: descriptor.originalFilename,
                recordedAt: nil, title: nil, contextID: descriptor.contextID,
                consumeOriginal: true, securityScoped: false
            ), progress: nil
        )
    }

    func openFile(from url: URL, language: String) async throws -> ImportedSource {
        try await ingest(
            url: url, language: language,
            options: SourceIntakeOptions(
                origin: .openURL, originalFilename: url.lastPathComponent,
                recordedAt: nil, title: nil, contextID: nil,
                consumeOriginal: false, securityScoped: true
            ), progress: nil
        )
    }

    func adoptLegacyImport(at url: URL, language: String, title: String?) async throws -> ImportedSource {
        try await ingest(
            url: url, language: language,
            options: SourceIntakeOptions(
                origin: .legacyImport, originalFilename: url.lastPathComponent,
                recordedAt: nil, title: title, contextID: nil,
                consumeOriginal: false, securityScoped: false
            ), progress: nil
        )
    }

    func intakeRecords(staleAfter seconds: TimeInterval = 300, now: Date = Date()) throws -> [IntakeRecord] {
        let root = try stagingBase()
        let directories = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return directories.compactMap { directory in
            let recordURL = directory.appending(path: "intake.json")
            guard let data = try? Data(contentsOf: recordURL), var record = try? JSONDecoder().decode(IntakeRecord.self, from: data) else { return nil }
            if record.stage.isTransitional,
               let changed = RFC3339.date(from: record.stageChangedAt), now.timeIntervalSince(changed) > seconds {
                record.transition(to: .interrupted, error: "The app stopped while this import was in progress.", now: now)
                try? JSONFile.encode(record).write(to: recordURL, options: .atomic)
            }
            return record
        }.sorted { $0.createdAt > $1.createdAt }
    }

    func removeIntake(_ record: IntakeRecord) throws {
        let directory = try stagingBase().appending(path: record.importID, directoryHint: .isDirectory)
        guard directory.deletingLastPathComponent().standardizedFileURL == (try stagingBase()).standardizedFileURL else { return }
        if fileManager.fileExists(atPath: directory.path) { try fileManager.removeItem(at: directory) }
    }

    func retryIntake(
        _ record: IntakeRecord, language: String,
        progress: (@Sendable (IntakeRecord) -> Void)? = nil
    ) async throws -> ImportedSource {
        let directory = try stagingBase().appending(path: record.importID, directoryHint: .isDirectory)
        guard let source = firstAudio(in: directory) else { throw WorkerError.unreadableAudio("The preserved temporary audio is missing") }
        let result = try await ingest(
            url: source, language: language,
            options: SourceIntakeOptions(
                origin: .ipadFiles, originalFilename: record.originalFilename,
                recordedAt: nil, title: nil, contextID: nil,
                consumeOriginal: false, securityScoped: false
            ), progress: progress, retryCount: record.retryCount + 1
        )
        try? fileManager.removeItem(at: directory)
        return result
    }

    private func ingest(
        url: URL, language: String, options: SourceIntakeOptions,
        progress: (@Sendable (IntakeRecord) -> Void)?, retryCount: Int = 0
    ) async throws -> ImportedSource {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { throw WorkerError.unsupportedFormat }
        let importID = try UUIDv7.generate()
        let stagingRoot = try stagingBase().appending(path: importID, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let staged = stagingRoot.appending(path: "source.\(ext)")
        var intake = IntakeRecord(importID: importID, mechanism: options.origin.rawValue, originalFilename: options.originalFilename)
        intake.retryCount = retryCount
        try updateIntake(&intake, stage: .queued, in: stagingRoot, progress: progress)

        let hasScope = options.securityScoped && url.startAccessingSecurityScopedResource()
        defer { if hasScope { url.stopAccessingSecurityScopedResource() } }

        do {
            let expectedSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let available = RecordingCapacity.importantUsageBytes(at: stagingRoot) ?? Int64.max
            guard available > Int64(expectedSize) + 64 * 1_024 * 1_024 else { throw WorkerError.insufficientStorage }

            try updateIntake(&intake, stage: .copying, in: stagingRoot, progress: progress)
            if options.securityScoped && hasScope { try coordinatedCopy(from: url, to: staged) }
            else { try fileManager.copyItem(at: url, to: staged) }
            try Task.checkCancellation()
            intake.temporaryFilename = staged.lastPathComponent
            let byteCount = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            intake.temporaryBytes = byteCount
            intake.temporaryExists = true
            guard expectedSize <= 0 || byteCount == expectedSize else {
                throw WorkerError.unreadableAudio("The source changed while it was being copied")
            }

            try updateIntake(&intake, stage: .hashing, in: stagingRoot, progress: progress)
            let hash = try sha256(of: staged)
            try Task.checkCancellation()
            try updateIntake(&intake, stage: .deduplicating, in: stagingRoot, progress: progress)
            if let existing = try await existingSource(sha256: hash, bytes: byteCount) {
                try? fileManager.removeItem(at: stagingRoot)
                if options.consumeOriginal { try? fileManager.removeItem(at: url) }
                progress?(readyRecord(from: intake))
                return existing
            }

            try updateIntake(&intake, stage: .inspecting, in: stagingRoot, progress: progress)
            _ = try AVAudioFile(forReading: staged)
            let durationMs = try await MediaDuration.milliseconds(for: staged)
            try Task.checkCancellation()

            try updateIntake(&intake, stage: .creatingJob, in: stagingRoot, progress: progress)
            let jobID = try UUIDv7.generate()
            let bundleFilename = "source.\(ext)"
            let jobs = try jobsRoot()
            let jobRoot = jobs.appending(path: jobID, directoryHint: .isDirectory)
            let publication = jobs.appending(
                path: ".\(jobID)-\(UUID().uuidString).staging", directoryHint: .isDirectory
            )
            try fileManager.createDirectory(at: publication, withIntermediateDirectories: false)
            defer { try? fileManager.removeItem(at: publication) }
            let stagedDestination = publication.appending(path: bundleFilename)
            let destination = jobRoot.appending(path: bundleFilename)
            intake.targetPath = "Jobs/\(jobID)/\(bundleFilename)"
            try JSONFile.encode(intake).write(to: stagingRoot.appending(path: "intake.json"), options: .atomic)
            try fileManager.copyItem(at: staged, to: stagedDestination)
            let job = TranscriptionJob(
                jobID: jobID, createdAt: RFC3339.string(from: Date()), language: language, engine: "auto",
                source: SourceDescription(
                    origin: options.origin.rawValue, file: bundleFilename,
                    originalFilename: safeOriginalFilename(options.originalFilename),
                    bytes: byteCount, sha256: hash, recordedAt: options.recordedAt
                )
            )
            try ContractValidation.validate(job)
            try encode(job).write(to: publication.appending(path: "job.json"), options: .atomic)
            let metadata = ManagedSourceMetadata(
                jobID: jobID,
                title: normalizedTitle(options.title) ?? url.deletingPathExtension().lastPathComponent,
                origin: options.origin.rawValue,
                createdAt: options.recordedAt ?? job.createdAt,
                durationMs: durationMs, audioBytes: byteCount,
                contextID: options.contextID
            )
            try encode(metadata).write(to: publication.appending(path: "source.json"), options: .atomic)
            try Task.checkCancellation()
            // Publish the complete source bundle with one same-volume rename.
            // Hidden interrupted staging directories are ignored by LibraryStore.
            try fileManager.moveItem(at: publication, to: jobRoot)
            try updateIntake(&intake, stage: .ready, in: stagingRoot, progress: progress)
            try? fileManager.removeItem(at: stagingRoot)
            if options.consumeOriginal { try? fileManager.removeItem(at: url) }
            return ImportedSource(
                job: job, localURL: destination,
                originalFilename: job.source.originalFilename ?? bundleFilename,
                byteCount: byteCount, sha256: hash, durationMs: durationMs
            )
        } catch is CancellationError {
            try? updateIntake(
                &intake, stage: .interrupted,
                error: "The import was cancelled. The temporary source was preserved for retry.",
                in: stagingRoot, progress: progress
            )
            throw CancellationError()
        } catch {
            try? updateIntake(&intake, stage: .failed, error: error.localizedDescription, in: stagingRoot, progress: progress)
            let value = error as NSError
            if value.domain == NSPOSIXErrorDomain, value.code == ENOSPC { throw WorkerError.insufficientStorage }
            if let error = error as? WorkerError { throw error }
            throw WorkerError.unreadableAudio(error.localizedDescription)
        }
    }

    private func updateIntake(
        _ record: inout IntakeRecord, stage: IntakeStage, error: String? = nil,
        in directory: URL, progress: (@Sendable (IntakeRecord) -> Void)?
    ) throws {
        record.transition(to: stage, error: error)
        try JSONFile.encode(record).write(to: directory.appending(path: "intake.json"), options: .atomic)
        progress?(record)
    }

    private func readyRecord(from value: IntakeRecord) -> IntakeRecord {
        var result = value
        result.transition(to: .ready)
        return result
    }

    private func normalizedTitle(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    private func existingSource(sha256: String, bytes: Int?) async throws -> ImportedSource? {
        for directory in try fileManager.contentsOfDirectory(
            at: jobsRoot(), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) {
            guard let data = try? Data(contentsOf: directory.appending(path: "job.json")),
                  let job = try? JSONDecoder().decode(TranscriptionJob.self, from: data),
                  job.source.sha256 == sha256, bytes == nil || job.source.bytes == bytes else { continue }
            let localURL = directory.appending(path: job.source.file)
            guard fileManager.fileExists(atPath: localURL.path) else { continue }
            let storedBytes: Int
            if let knownBytes = job.source.bytes {
                storedBytes = knownBytes
            } else {
                storedBytes = try localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            }
            return ImportedSource(
                job: job, localURL: localURL,
                originalFilename: job.source.originalFilename ?? job.source.file,
                byteCount: storedBytes, sha256: sha256,
                durationMs: try await MediaDuration.milliseconds(for: localURL)
            )
        }
        return nil
    }

    private func coordinatedCopy(from source: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
            do { try fileManager.copyItem(at: readableURL, to: destination) }
            catch { copyError = error }
        }
        if let error = coordinationError ?? copyError as NSError? { throw error }
    }

    private func coordinatedHash(of source: URL) throws -> String {
        var coordinationError: NSError?
        var hashResult: Result<String, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
            hashResult = Result { try sha256(of: readableURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let hashResult else { throw WorkerError.unreadableAudio("The file provider did not supply the source") }
        return try hashResult.get()
    }

    private func applicationSupportRoot() throws -> URL {
        if let rootOverride {
            try fileManager.createDirectory(at: rootOverride, withIntermediateDirectories: true)
            return rootOverride
        }
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw WorkerError.unreadableAudio("Application Support is unavailable")
        }
        let root = base.appending(path: "ULTRANSC", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func jobsRoot() throws -> URL {
        let root = try applicationSupportRoot().appending(path: "Jobs", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func stagingBase() throws -> URL {
        let root = try applicationSupportRoot().appending(path: "Staging", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func firstAudio(in directory: URL) -> URL? {
        ((try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .first { supportedExtensions.contains($0.pathExtension.lowercased()) }
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func safeOriginalFilename(_ value: String) -> String {
        let cleaned = value.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "_")
        return cleaned == "." || cleaned == ".." || cleaned.isEmpty ? "imported-audio" : cleaned
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0a)
        return data
    }
}
