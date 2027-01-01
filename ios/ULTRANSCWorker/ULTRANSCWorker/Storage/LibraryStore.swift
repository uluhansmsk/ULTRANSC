import Foundation

struct StorageOverview: Equatable, Sendable {
    let sourceCount: Int
    let audioBytes: Int64
    let generatedBytes: Int64
    var totalBytes: Int64 { audioBytes + generatedBytes }
}

actor LibraryStore {
    private let fileManager: FileManager
    private let paths: AppPaths

    init(root: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        paths = try AppPaths(root: root, fileManager: fileManager)
        try fileManager.createDirectory(at: paths.jobs, withIntermediateDirectories: true)
    }

    func items() async throws -> [LibraryItem] {
        var seen = Set<String>()
        var values: [LibraryItem] = []
        for root in paths.discoveredRoots(fileManager: fileManager) {
            let jobs = root.appending(path: "Jobs", directoryHint: .isDirectory)
            let directories = (try? fileManager.contentsOfDirectory(at: jobs, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for directory in directories {
                if let item = try? await makeItem(directory: directory) { values.append(item) }
            }
        }
        return values.filter { seen.insert($0.jobID).inserted }
            .sorted { $0.metadata.createdAt > $1.metadata.createdAt }
    }

    func legacyItems() -> [LegacyLibraryItem] {
        var values: [LegacyLibraryItem] = []
        var seen = Set<String>()
        for root in paths.discoveredRoots(fileManager: fileManager) {
            let imports = root.appending(path: "Imports", directoryHint: .isDirectory)
            for directory in childDirectories(imports) {
                guard let audio = firstAudio(in: directory) else { continue }
                let id = "legacy_import:\(directory.standardizedFileURL.path)"
                guard seen.insert(id).inserted else { continue }
                values.append(LegacyLibraryItem(
                    id: id, kind: .legacyImport,
                    title: audio.deletingPathExtension().lastPathComponent,
                    directoryURL: directory, audioURL: audio, resultURL: nil,
                    createdAt: creationDate(audio), canonicalResultIsValid: false,
                    adoptionID: adoptionID(directory)
                ))
            }
            let bundles = root.appending(path: "Bundles", directoryHint: .isDirectory)
            for directory in childDirectories(bundles) {
                let resultURL = directory.appending(path: "result.json")
                guard fileManager.fileExists(atPath: resultURL.path) else { continue }
                let id = "legacy_bundle:\(directory.standardizedFileURL.path)"
                guard seen.insert(id).inserted else { continue }
                let result = try? decode(TranscriptionResult.self, at: resultURL)
                let valid = result.map { (try? ContractValidation.validate($0)) != nil } ?? false
                let job = try? decode(TranscriptionJob.self, at: directory.appending(path: "job.json"))
                let title = job?.source.originalFilename.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
                    ?? directory.lastPathComponent
                values.append(LegacyLibraryItem(
                    id: id, kind: .legacyBundle, title: title,
                    directoryURL: directory, audioURL: nil, resultURL: resultURL,
                    createdAt: creationDate(resultURL), canonicalResultIsValid: valid,
                    adoptionID: adoptionID(directory)
                ))
            }
        }
        return values.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    func markLegacyAdopted(_ item: LegacyLibraryItem) throws -> String {
        if let existing = adoptionID(item.directoryURL) { return existing }
        let adoptionID = try UUIDv7.generate()
        let payload: [String: Any] = [
            "schema": "ultransc.legacy-adoption", "version": 1,
            "adoption_id": adoptionID, "adopted_at": RFC3339.string(from: Date()),
            "origin": item.kind.rawValue
        ]
        try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: item.directoryURL.appending(path: "legacy-adoption.json"), options: .atomic)
        return adoptionID
    }

    func storageDiagnostics(pendingImports: Int) -> StorageDiagnostics {
        let roots = paths.discoveredRoots(fileManager: fileManager).map { root in
            StorageRootDiagnostic(
                path: root.path, isCurrent: root.standardizedFileURL == paths.root.standardizedFileURL,
                jobs: childDirectories(root.appending(path: "Jobs", directoryHint: .isDirectory)).count,
                legacyImports: childDirectories(root.appending(path: "Imports", directoryHint: .isDirectory)).count,
                legacyBundles: childDirectories(root.appending(path: "Bundles", directoryHint: .isDirectory)).count,
                activeRecordings: childDirectories(root.appending(path: "ActiveRecordings", directoryHint: .isDirectory)).count
            )
        }.filter { $0.isCurrent || $0.jobs + $0.legacyImports + $0.legacyBundles + $0.activeRecordings > 0 }
        return StorageDiagnostics(roots: roots, pendingImports: pendingImports)
    }

    func rebuildIndex() async throws -> LibraryIndexReport {
        let sources = try await items()
        let legacy = legacyItems()
        var malformed = 0
        var orphan = 0
        for root in paths.discoveredRoots(fileManager: fileManager) {
            for directory in childDirectories(root.appending(path: "Jobs", directoryHint: .isDirectory)) {
                let jobURL = directory.appending(path: "job.json")
                guard let job = try? decode(TranscriptionJob.self, at: jobURL),
                      (try? ContractValidation.validate(job)) != nil else { malformed += 1; continue }
                if !fileManager.fileExists(atPath: directory.appending(path: job.source.file).path) { orphan += 1 }
            }
        }
        malformed += legacy.filter { $0.kind == .legacyBundle && !$0.canonicalResultIsValid }.count
        return LibraryIndexReport(sources: sources.count, legacyItems: legacy.count, malformedEntries: malformed, orphanEntries: orphan)
    }

    func loadSource(jobID: String) async throws -> ImportedSource {
        let directory = try jobDirectory(jobID: jobID)
        let job = try decode(TranscriptionJob.self, at: directory.appending(path: "job.json"))
        let sourceURL = directory.appending(path: job.source.file)
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw WorkerError.unreadableAudio("The managed audio file is missing")
        }
        let bytes: Int
        if let known = job.source.bytes { bytes = known }
        else { bytes = try sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        let duration: Int
        if let known = try? decode(ManagedSourceMetadata.self, at: directory.appending(path: "source.json")).durationMs,
           known > 0 {
            duration = known
        } else {
            duration = try await MediaDuration.milliseconds(for: sourceURL)
        }
        return ImportedSource(
            job: job, localURL: sourceURL,
            originalFilename: job.source.originalFilename ?? job.source.file,
            byteCount: bytes, sha256: job.source.sha256 ?? "", durationMs: duration
        )
    }

    func metadata(jobID: String) throws -> ManagedSourceMetadata {
        let directory = try jobDirectory(jobID: jobID)
        return try metadata(directory: directory, job: decode(TranscriptionJob.self, at: directory.appending(path: "job.json")))
    }

    func updateMetadata(_ metadata: ManagedSourceMetadata) throws {
        var value = metadata
        value.updatedAt = RFC3339.string(from: Date())
        let directory = try jobDirectory(jobID: value.jobID)
        try JSONFile.encode(value).write(to: directory.appending(path: "source.json"), options: .atomic)
    }

    func deleteRun(jobID: String, runID: String) throws {
        try validateComponent(runID)
        let url = try jobDirectory(jobID: jobID).appending(path: "runs/\(runID)", directoryHint: .isDirectory)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    func deleteSource(jobID: String) throws {
        let url = try jobDirectory(jobID: jobID)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    func storageOverview() async throws -> StorageOverview {
        let values = try await items()
        return StorageOverview(
            sourceCount: values.count,
            audioBytes: values.reduce(0) { $0 + Int64($1.metadata.audioBytes) },
            generatedBytes: values.reduce(0) { $0 + Int64($1.generatedBytes) }
        )
    }

    func jobsRoot(jobID: String) throws -> URL {
        try jobDirectory(jobID: jobID).deletingLastPathComponent()
    }

    func legacyStatus() -> String? {
        let imports = (try? fileManager.contentsOfDirectory(atPath: paths.legacyImports.path).isEmpty == false) ?? false
        let bundles = (try? fileManager.contentsOfDirectory(atPath: paths.legacyBundles.path).isEmpty == false) ?? false
        guard imports || bundles else { return nil }
        return "Previous Phase 2 files are preserved and shown under Previous ULTRANSC Data. Adoption never fabricates historical run, device, or thermal metadata."
    }

    private func makeItem(directory: URL) async throws -> LibraryItem {
        let job = try decode(TranscriptionJob.self, at: directory.appending(path: "job.json"))
        var metadata = try metadata(directory: directory, job: job)
        let runsURL = directory.appending(path: "runs", directoryHint: .isDirectory)
        let runDirectories = (try? fileManager.contentsOfDirectory(at: runsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let runs: [(metadata: RunMetadata, directory: URL)] = runDirectories.compactMap { directory in
            guard let metadata = try? decode(RunMetadata.self, at: directory.appending(path: "run.json")),
                  metadata.jobID == job.jobID, metadata.runID == directory.lastPathComponent else { return nil }
            return (metadata, directory)
        }
        let latest = runs.sorted { $0.metadata.startedAt > $1.metadata.startedAt }.first.map {
            LibraryRunSummary(
                runID: $0.metadata.runID, mode: $0.metadata.configuration.mode, status: $0.metadata.status,
                startedAt: $0.metadata.startedAt, processingMs: $0.metadata.processingMs,
                presetID: TranscriptionPreset.inferred(from: $0.metadata.configuration)?.rawValue,
                resultAvailable: fileManager.fileExists(atPath: $0.directory.appending(path: "result.json").path)
            )
        }
        let hasCompletedRun = runs.contains {
            $0.metadata.status == .completed
                && fileManager.fileExists(atPath: $0.directory.appending(path: "result.json").path)
        }
        let generated = runDirectories.reduce(0) { $0 + directorySize($1) }
        if metadata.durationMs <= 0 {
            let sourceURL = directory.appending(path: job.source.file)
            let resolvedDuration: Int? = if fileManager.fileExists(atPath: sourceURL.path) {
                try? await MediaDuration.milliseconds(for: sourceURL)
            } else { nil }
            let historicalDuration = resolvedDuration ?? runDirectories.lazy.compactMap {
                try? self.decode(TranscriptionResult.self, at: $0.appending(path: "result.json")).source.durationMs
            }.first
            if let duration = historicalDuration, duration > 0 {
                metadata = replacingDuration(metadata, with: duration)
            }
        }
        return LibraryItem(
            jobID: job.jobID, metadata: metadata, sourceFilename: job.source.file,
            sha256: job.source.sha256, runCount: runs.count,
            latestRun: latest, hasCompletedRun: hasCompletedRun, generatedBytes: generated
        )
    }

    private func replacingDuration(_ value: ManagedSourceMetadata, with duration: Int) -> ManagedSourceMetadata {
        var resolved = ManagedSourceMetadata(
            jobID: value.jobID, title: value.title, origin: value.origin,
            createdAt: value.createdAt, durationMs: duration, audioBytes: value.audioBytes,
            course: value.course, lecture: value.lecture, professor: value.professor,
            notes: value.notes, contextID: value.contextID,
            vocabularyProfileID: value.vocabularyProfileID
        )
        resolved.updatedAt = value.updatedAt
        return resolved
    }

    private func metadata(directory: URL, job: TranscriptionJob) throws -> ManagedSourceMetadata {
        if let value = try? decode(ManagedSourceMetadata.self, at: directory.appending(path: "source.json")) { return value }
        let sourceURL = directory.appending(path: job.source.file)
        let bytes = job.source.bytes ?? ((try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let title = URL(fileURLWithPath: job.source.originalFilename ?? job.source.file).deletingPathExtension().lastPathComponent
        return ManagedSourceMetadata(
            jobID: job.jobID, title: title, origin: job.source.origin,
            createdAt: job.source.recordedAt ?? job.createdAt,
            durationMs: 0, audioBytes: bytes
        )
    }

    private func directorySize(_ root: URL) -> Int {
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in enumerator { total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return total
    }

    private func decode<T: Decodable>(_ type: T.Type, at url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private func childDirectories(_ root: URL) -> [URL] {
        ((try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    private func firstAudio(in directory: URL) -> URL? {
        ((try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .first { ["m4a", "wav", "mp3"].contains($0.pathExtension.lowercased()) }
    }

    private func creationDate(_ url: URL) -> Date? {
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else { return nil }
        return values.creationDate ?? values.contentModificationDate
    }

    private func adoptionID(_ directory: URL) -> String? {
        guard let data = try? Data(contentsOf: directory.appending(path: "legacy-adoption.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["adoption_id"] as? String
    }

    private func validateComponent(_ value: String) throws {
        guard !value.isEmpty, value != ".", value != "..", !value.contains("/"), !value.contains("\\") else {
            throw WorkerError.exportFailed("Invalid storage identity")
        }
    }

    private func jobDirectory(jobID: String) throws -> URL {
        try validateComponent(jobID)
        for root in paths.discoveredRoots(fileManager: fileManager) {
            let directory = root.appending(path: "Jobs/\(jobID)", directoryHint: .isDirectory)
            if fileManager.fileExists(atPath: directory.appending(path: "job.json").path) {
                return directory
            }
        }
        throw WorkerError.exportFailed("The source no longer exists")
    }
}
