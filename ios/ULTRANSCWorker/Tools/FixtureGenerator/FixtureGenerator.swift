import Foundation

@main
struct FixtureGenerator {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw ULTRANSCContractError.invalid("Usage: fixture-generator OUTPUT_DIRECTORY")
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let hash = String(repeating: "a", count: 64)
        let job = TranscriptionJob(
            jobID: "01a10bef-6200-7ca2-abea-5c51abf0f30a",
            createdAt: "2026-10-05T08:00:00Z",
            language: "en-US",
            source: SourceDescription(origin: "ipad_files", file: "source.m4a", originalFilename: "ECT Lecture 07.m4a", bytes: 48_234_567, sha256: hash, recordedAt: nil),
            metadata: ["course": .string("ECT")]
        )
        let result = TranscriptionResult(
            jobID: job.jobID,
            language: "en-US",
            engine: EngineIdentity(id: "apple-speech", version: nil),
            source: ResultSource(file: "source.m4a", durationMs: 5_000, bytes: 48_234_567, sha256: hash),
            segments: [
                TranscriptSegment(index: 0, startMs: 0, endMs: 2_500, text: "The Jacobian is evaluated here.", confidence: nil),
                TranscriptSegment(index: 1, startMs: 2_500, endMs: 5_000, text: "Then compute the Hessian.", confidence: nil),
            ],
            metrics: ProcessingMetrics(startedAt: "2026-10-05T08:00:01Z", completedAt: "2026-10-05T08:00:03Z", processingMs: 2_000)
        )
        try ContractValidation.validate(job)
        try ContractValidation.validate(result)
        try encode(job).write(to: output.appendingPathComponent("job.json"))
        try encode(result).write(to: output.appendingPathComponent("result.json"))
        try Data(TranscriptRenderer.txt(result).utf8).write(to: output.appendingPathComponent("transcript.txt"))
        try Data(TranscriptRenderer.srt(result).utf8).write(to: output.appendingPathComponent("transcript.srt"))
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0a)
        return data
    }
}
