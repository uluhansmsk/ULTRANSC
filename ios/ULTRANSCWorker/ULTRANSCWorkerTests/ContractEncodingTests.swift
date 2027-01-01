import Foundation
import Testing
@testable import ULTRANSCContract

struct ContractEncodingTests {
    @Test func unknownV1FieldsAreRejectedAtEveryCanonicalBoundary() throws {
        let job = Data("""
        {"schema":"ultransc.job","version":1,"job_id":"0199d2be-4e00-7000-8000-000000000001","created_at":"2026-10-05T10:00:00Z","language":"en-US","engine":"auto","source":{"origin":"ipad_files","file":"source.m4a","unexpected":true}}
        """.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(TranscriptionJob.self, from: job) }

        let result = Data("""
        {"schema":"ultransc.result","version":1,"job_id":"0199d2be-4e00-7000-8000-000000000001","status":"completed","language":"en-US","engine":{"id":"apple-speech"},"source":{"file":"source.m4a","duration_ms":1000},"segments":[{"index":0,"start_ms":0,"end_ms":1000,"text":"test","unexpected":true}],"metrics":{"started_at":"2026-10-05T10:00:00Z","completed_at":"2026-10-05T10:00:01Z","processing_ms":1000}}
        """.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(TranscriptionResult.self, from: result) }
    }
    @Test func validJobEncodingMatchesV1Keys() throws {
        let job = sampleJob()
        try ContractValidation.validate(job)
        let object = try #require(JSONSerialization.jsonObject(with: encode(job)) as? [String: Any])
        #expect(object["schema"] as? String == "ultransc.job")
        #expect(object["version"] as? Int == 1)
        #expect(object["job_id"] as? String == job.jobID)
        #expect(object["created_at"] as? String == "2026-10-05T08:00:00Z")
        #expect((object["source"] as? [String: Any])?["original_filename"] as? String == "Lezione β.m4a")
    }

    @Test func validResultEncodingAndUnicodeMetadata() throws {
        let job = sampleJob(metadata: ["course": .string("Analisi Matematica II"), "teacher": .string("Öğretmen")])
        let result = sampleResult()
        try ContractValidation.validate(job)
        try ContractValidation.validate(result)
        let decoded = try JSONDecoder().decode(TranscriptionJob.self, from: encode(job))
        #expect(decoded == job)
        #expect(job.metadata?["teacher"] == .string("Öğretmen"))
    }

    @Test func optionalMetadataIsOmitted() throws {
        let object = try #require(JSONSerialization.jsonObject(with: encode(sampleJob())) as? [String: Any])
        #expect(object["metadata"] == nil)
        #expect(object["vocabulary"] == nil)
    }

    @Test func nonFiniteMetadataIsRejected() {
        let job = sampleJob(metadata: ["bad": .number(.infinity)])
        #expect(throws: ULTRANSCContractError.self) { try ContractValidation.validate(job) }
    }

    @Test func uuidV7ShapeAndChronologicalPrefix() throws {
        let first = try UUIDv7.generate(now: Date(timeIntervalSince1970: 1_791_201_600.000))
        let second = try UUIDv7.generate(now: Date(timeIntervalSince1970: 1_791_201_600.001))
        try ContractValidation.validateUUIDv7(first)
        #expect(first[first.index(first.startIndex, offsetBy: 14)] == "7")
        #expect("89ab".contains(first[first.index(first.startIndex, offsetBy: 19)]))
        #expect(first < second)
    }

    @Test func dateAndSHA256RepresentationsMatchContract() throws {
        #expect(RFC3339.string(from: Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00Z")
        #expect(RFC3339.date(from: "2026-10-05T10:00:00+02:00") != nil)
        var job = sampleJob()
        try ContractValidation.validate(job)
        #expect(job.source.sha256 == String(repeating: "a", count: 64))
        job = TranscriptionJob(
            jobID: job.jobID,
            createdAt: job.createdAt,
            language: job.language,
            source: SourceDescription(origin: "ipad_files", file: "source.m4a", originalFilename: nil, bytes: 1, sha256: "A" + String(repeating: "a", count: 63), recordedAt: nil)
        )
        #expect(throws: ULTRANSCContractError.self) { try ContractValidation.validate(job) }
    }
}

private func sampleJob(metadata: [String: JSONValue]? = nil) -> TranscriptionJob {
    TranscriptionJob(
        jobID: "01a10bef-6200-7ca2-abea-5c51abf0f30a",
        createdAt: "2026-10-05T08:00:00Z",
        language: "en-US",
        source: SourceDescription(
            origin: "ipad_files",
            file: "source.m4a",
            originalFilename: "Lezione β.m4a",
            bytes: 42,
            sha256: String(repeating: "a", count: 64),
            recordedAt: nil
        ),
        metadata: metadata
    )
}

private func sampleResult() -> TranscriptionResult {
    TranscriptionResult(
        jobID: "01a10bef-6200-7ca2-abea-5c51abf0f30a",
        language: "en-US",
        engine: EngineIdentity(id: "apple-speech", version: nil),
        source: ResultSource(file: "source.m4a", durationMs: 2_000, bytes: 42, sha256: String(repeating: "a", count: 64)),
        segments: [TranscriptSegment(index: 0, startMs: 0, endMs: 2_000, text: "Jacobian ∇", confidence: nil)],
        metrics: ProcessingMetrics(startedAt: "2026-10-05T08:00:00Z", completedAt: "2026-10-05T08:00:01Z", processingMs: 1_000)
    )
}

private func encode<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(value)
}
