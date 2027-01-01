import Foundation
import Testing
@testable import ULTRANSCContract

struct RunMetadataTests {
    @Test func rerunsGetFreshIdentityAndKeepJobIdentity() throws {
        let jobID = try UUIDv7.generate(now: Date(timeIntervalSince1970: 1_700_000_000))
        let first = try UUIDv7.generate(now: Date(timeIntervalSince1970: 1_700_000_001))
        let second = try UUIDv7.generate(now: Date(timeIntervalSince1970: 1_700_000_002))
        #expect(first != second)
        #expect(jobID != first)
        try ContractValidation.validateUUIDv7(first)
        try ContractValidation.validateUUIDv7(second)
    }

    @Test func rtfAndEngineConfigurationAreDeterministic() {
        #expect(RunMetadata.realTimeFactor(processingMs: 62_000, sourceDurationMs: 5_000_000) == 0.0124)
        #expect(RunMetadata.realTimeFactor(processingMs: 10, sourceDurationMs: 0) == 0)
        let request = TranscriptionRequest(
            language: "en-US", mode: .academic,
            academic: AcademicOptions(farField: true, atypicalSpeech: false, vocabularyProfileID: "mathematical-analysis", customLanguageModelID: nil),
            vocabulary: ["Jacobian", "Hessian"]
        )
        let record = EngineConfigurationRecord(request: request)
        #expect(record.mode == "academic")
        #expect(record.farField == true)
        #expect(record.atypicalSpeech == false)
        #expect(record.vocabularyCount == 2)
    }

    @Test func runSidecarEncodesVersionedNoncanonicalSchema() throws {
        let request = TranscriptionRequest(language: "en-US", mode: .fast, academic: nil, vocabulary: [])
        let run = RunMetadata(
            runID: try UUIDv7.generate(), jobID: try UUIDv7.generate(), status: .completed,
            engine: EngineIdentity(id: "apple-speech", version: nil),
            configuration: EngineConfigurationRecord(request: request),
            startedAt: "2026-10-04T20:00:00Z", completedAt: "2026-10-04T20:01:00Z",
            processingMs: 60_000, sourceDurationMs: 5_000_000, realTimeFactor: 0.012,
            device: RunDevice(model: "iPad13,17", os: "iPadOS 26.0", lowPowerMode: false),
            thermal: ThermalRecord(start: .nominal, peak: .serious, end: .fair, transitions: []), failure: nil
        )
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(run)) as? [String: Any]
        #expect(object?["schema"] as? String == "ultransc.run")
        #expect(object?["version"] as? Int == 1)
        #expect(object?["job_id"] as? String == run.jobID)
        #expect(object?["run_id"] as? String == run.runID)
    }

    @Test func thermalSeverityOrderingTracksPeak() {
        #expect(max(ThermalLevel.nominal, .serious) == .serious)
        #expect(max(ThermalLevel.critical, .fair) == .critical)
    }
}
