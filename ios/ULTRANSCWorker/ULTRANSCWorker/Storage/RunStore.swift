import Foundation

struct CompletedBundle: Sendable {
    let url: URL
    let result: TranscriptionResult
    let run: RunMetadata
}

struct RunHistoryItem: Identifiable, Sendable {
    var id: String { run.runID }
    let run: RunMetadata
    let result: TranscriptionResult?
    let failure: WhisperFailureDocument?
    let quality: TranscriptQualityDocument?
    let url: URL

    var hasReadableTranscript: Bool { run.status == .completed && result != nil }
    var hasQualityWarning: Bool { quality?.repetitionWarning == true }
}

actor RunStore {
    private let fileManager: FileManager
    private let jobsRootOverride: URL?

    init(jobsRoot: URL? = nil, fileManager: FileManager = .default) {
        self.jobsRootOverride = jobsRoot
        self.fileManager = fileManager
    }

    func write(
        job: TranscriptionJob, result: TranscriptionResult, run: RunMetadata,
        diagnostics: EngineOutputDocument, quality: TranscriptQualityDocument? = nil
    ) throws -> CompletedBundle {
        try ContractValidation.validate(job)
        try ContractValidation.validate(result)
        guard job.jobID == result.jobID, run.jobID == job.jobID, diagnostics.jobID == job.jobID,
              run.runID == diagnostics.runID, job.source.file == result.source.file,
              job.source.bytes == result.source.bytes, job.source.sha256 == result.source.sha256 else {
            throw ULTRANSCContractError.invalid("Job, result, run, and source identity do not match")
        }
        if let quality {
            guard quality.jobID == job.jobID, quality.runID == run.runID else {
                throw ULTRANSCContractError.invalid("Transcript quality metadata does not match the job and run")
            }
        }
        let publication = try publicationDirectories(jobID: job.jobID, runID: run.runID)
        defer { try? fileManager.removeItem(at: publication.staging) }
        try encode(job).write(to: publication.staging.appending(path: "job.json"), options: .atomic)
        try encode(result).write(to: publication.staging.appending(path: "result.json"), options: .atomic)
        try Data(TranscriptRenderer.txt(result).utf8).write(to: publication.staging.appending(path: "transcript.txt"), options: .atomic)
        try Data(TranscriptRenderer.srt(result).utf8).write(to: publication.staging.appending(path: "transcript.srt"), options: .atomic)
        try encode(diagnostics).write(to: publication.staging.appending(path: "engine-output.json"), options: .atomic)
        if let quality { try encode(quality).write(to: publication.staging.appending(path: "quality.json"), options: .atomic) }
        // The final directory appears only after every required artifact has
        // been written. A crash or failed write leaves, at worst, a hidden
        // staging directory that normal history scans ignore.
        try encode(run).write(to: publication.staging.appending(path: "run.json"), options: .atomic)
        try fileManager.moveItem(at: publication.staging, to: publication.final)
        let runURL = publication.final
        return CompletedBundle(url: runURL, result: result, run: run)
    }

    func writeIncomplete(_ run: RunMetadata, failure: WhisperFailureDocument? = nil) throws {
        let publication = try publicationDirectories(jobID: run.jobID, runID: run.runID)
        defer { try? fileManager.removeItem(at: publication.staging) }
        if let failure {
            try encode(failure).write(to: publication.staging.appending(path: "failure.json"), options: .atomic)
        }
        try encode(run).write(to: publication.staging.appending(path: "run.json"), options: .atomic)
        try fileManager.moveItem(at: publication.staging, to: publication.final)
    }

    func history(jobID: String, includeResults: Bool = true) throws -> [RunHistoryItem] {
        try validateComponent(jobID)
        let runs = try jobsRoot().appending(path: "\(jobID)/runs", directoryHint: .isDirectory)
        guard fileManager.fileExists(atPath: runs.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: runs, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .compactMap { url in
                guard let runData = try? Data(contentsOf: url.appending(path: "run.json")),
                      let run = try? JSONDecoder().decode(RunMetadata.self, from: runData),
                      run.jobID == jobID, run.runID == url.lastPathComponent else { return nil }
                let result: TranscriptionResult?
                if includeResults {
                    let resultURL = url.appending(path: "result.json")
                    result = (try? Data(contentsOf: resultURL)).flatMap { data in
                        guard let decoded = try? JSONDecoder().decode(TranscriptionResult.self, from: data),
                              (try? ContractValidation.validate(decoded)) != nil else { return nil }
                        return decoded
                    }
                } else { result = nil }
                let failureURL = url.appending(path: "failure.json")
                let failure = (try? Data(contentsOf: failureURL)).flatMap {
                    try? JSONDecoder().decode(WhisperFailureDocument.self, from: $0)
                }
                let qualityURL = url.appending(path: "quality.json")
                var quality = (try? Data(contentsOf: qualityURL)).flatMap {
                    try? JSONDecoder().decode(TranscriptQualityDocument.self, from: $0)
                }
                if (quality == nil || quality?.version ?? 0 < TranscriptQualityDocument.currentVersion),
                   let result, run.engine.id == "whisper.cpp" {
                    quality = TranscriptQualityAnalyzer.analyze(
                        runID: run.runID, jobID: run.jobID, segments: result.segments
                    )
                    if let quality { try? encode(quality).write(to: qualityURL, options: .atomic) }
                }
                return RunHistoryItem(run: run, result: result, failure: failure, quality: quality, url: url)
            }
            .sorted { $0.run.startedAt > $1.run.startedAt }
    }

    private func publicationDirectories(jobID: String, runID: String) throws -> (staging: URL, final: URL) {
        try validateComponent(jobID)
        try validateComponent(runID)
        let runs = try jobsRoot().appending(path: "\(jobID)/runs", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: runs, withIntermediateDirectories: true)
        let final = runs.appending(path: runID, directoryHint: .isDirectory)
        guard !fileManager.fileExists(atPath: final.path) else {
            throw ULTRANSCContractError.invalid("A run with this identity already exists")
        }
        let staging = runs.appending(path: ".\(runID)-\(UUID().uuidString).staging", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        return (staging, final)
    }

    private func jobsRoot() throws -> URL {
        if let jobsRootOverride {
            try fileManager.createDirectory(at: jobsRootOverride, withIntermediateDirectories: true)
            return jobsRootOverride
        }
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw WorkerError.exportFailed("Application Support is unavailable")
        }
        let url = base.appending(path: "ULTRANSC/Jobs", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func validateComponent(_ value: String) throws {
        guard !value.isEmpty, value != ".", value != "..", !value.contains("/"), !value.contains("\\") else {
            throw ULTRANSCContractError.invalid("Invalid run storage identity")
        }
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0a)
        return data
    }
}
