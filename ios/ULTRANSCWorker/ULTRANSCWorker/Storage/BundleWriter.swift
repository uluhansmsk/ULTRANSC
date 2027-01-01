import Foundation
import UIKit

struct LegacyBenchmarkRecord: Codable, Sendable {
    let jobID: String
    let sourceDurationMs: Int
    let processingMs: Int
    let realTimeFactor: Double
    let locale: String
    let engine: String
    let device: String
    let system: String
    let success: Bool
    let failure: String?

    enum CodingKeys: String, CodingKey {
        case locale, engine, device, system, success, failure
        case jobID = "job_id"
        case sourceDurationMs = "source_duration_ms"
        case processingMs = "processing_ms"
        case realTimeFactor = "real_time_factor"
    }
}

struct LegacyCompletedBundle: Sendable {
    let url: URL
    let result: TranscriptionResult
    let benchmark: LegacyBenchmarkRecord
}

actor LegacyBundleWriter {
    private let fileManager = FileManager.default

    func write(job: TranscriptionJob, result: TranscriptionResult, benchmark: LegacyBenchmarkRecord) throws -> LegacyCompletedBundle {
        try ContractValidation.validate(job)
        try ContractValidation.validate(result)
        guard job.jobID == result.jobID, job.source.file == result.source.file,
              job.source.bytes == result.source.bytes, job.source.sha256 == result.source.sha256 else {
            throw ULTRANSCContractError.invalid("Job and result source identity do not match")
        }
        let bundleURL = try root(named: "Bundles").appending(path: job.jobID, directoryHint: .isDirectory)
        if fileManager.fileExists(atPath: bundleURL.path) { try fileManager.removeItem(at: bundleURL) }
        try fileManager.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try encode(job).write(to: bundleURL.appending(path: "job.json"), options: .atomic)
        try encode(result).write(to: bundleURL.appending(path: "result.json"), options: .atomic)
        try Data(TranscriptRenderer.txt(result).utf8).write(to: bundleURL.appending(path: "transcript.txt"), options: .atomic)
        try Data(TranscriptRenderer.srt(result).utf8).write(to: bundleURL.appending(path: "transcript.srt"), options: .atomic)

        let benchmarkURL = try root(named: "Benchmarks").appending(path: "\(job.jobID).json")
        try encode(benchmark).write(to: benchmarkURL, options: .atomic)
        return LegacyCompletedBundle(url: bundleURL, result: result, benchmark: benchmark)
    }

    func writeFailure(_ benchmark: LegacyBenchmarkRecord) throws {
        let url = try root(named: "Benchmarks").appending(path: "\(benchmark.jobID).json")
        try encode(benchmark).write(to: url, options: .atomic)
    }

    private func root(named child: String) throws -> URL {
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw WorkerError.exportFailed("Application Support is unavailable")
        }
        let url = base.appending(path: "ULTRANSC/\(child)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0a)
        return data
    }
}
