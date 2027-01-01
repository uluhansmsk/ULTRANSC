import Foundation
import Testing
@testable import ULTRANSCContract

struct Phase44HardeningTests {
    @Test func runPublicationIsAtomicAndExistingRunIsNeverOverwritten() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try makeRunFixture()
        let store = RunStore(jobsRoot: root)

        let bundle = try await store.write(
            job: fixture.job, result: fixture.result, run: fixture.run,
            diagnostics: fixture.diagnostics
        )
        #expect(FileManager.default.fileExists(atPath: bundle.url.appending(path: "result.json").path))
        #expect(FileManager.default.fileExists(atPath: bundle.url.appending(path: "run.json").path))

        await #expect(throws: Error.self) {
            try await store.writeIncomplete(fixture.run)
        }
        let history = try await store.history(jobID: fixture.job.jobID)
        #expect(history.count == 1)
        #expect(history[0].run.status == .completed)
        #expect(history[0].hasReadableTranscript)
        let runs = bundle.url.deletingLastPathComponent()
        let children = try FileManager.default.contentsOfDirectory(at: runs, includingPropertiesForKeys: nil)
        #expect(children.filter { $0.lastPathComponent.hasPrefix(".") }.isEmpty)
    }

    @Test func hiddenInterruptedRunPublicationIsIgnored() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try makeRunFixture()
        let runs = root.appending(path: "\(fixture.job.jobID)/runs", directoryHint: .isDirectory)
        let staging = runs.appending(path: ".interrupted.staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try JSONFile.encode(fixture.run).write(to: staging.appending(path: "run.json"), options: .atomic)

        let store = RunStore(jobsRoot: root)
        #expect(try await store.history(jobID: fixture.job.jobID).isEmpty)
    }

    @Test func activeWhisperResourcesCannotBeRemoved() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WhisperModelStore(root: root)

        await store.beginUsage(model: .smallEnglish, includesVAD: true)
        await #expect(throws: Error.self) { try await store.remove(.smallEnglish) }
        await #expect(throws: Error.self) { try await store.removeVADModel() }
        await store.endUsage(model: .smallEnglish, includesVAD: true)
        try await store.remove(.smallEnglish)
        try await store.removeVADModel()
    }

    @Test func discoveredHistoricalJobRootRemainsFullyUsable() async throws {
        let container = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: container) }
        let currentRoot = container.appending(path: "ULTRANSC", directoryHint: .isDirectory)
        let historicalJobs = container.appending(path: "Jobs", directoryHint: .isDirectory)
        let fixture = try makeRunFixture()
        let jobRoot = historicalJobs.appending(path: fixture.job.jobID, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: jobRoot, withIntermediateDirectories: true)
        try Data([0]).write(to: jobRoot.appending(path: fixture.job.source.file))
        try JSONFile.encode(fixture.job).write(to: jobRoot.appending(path: "job.json"), options: .atomic)
        try JSONFile.encode(ManagedSourceMetadata(
            jobID: fixture.job.jobID, title: "Historical", origin: fixture.job.source.origin,
            createdAt: fixture.job.createdAt, durationMs: 1_000, audioBytes: 1
        )).write(to: jobRoot.appending(path: "source.json"), options: .atomic)
        _ = try await RunStore(jobsRoot: historicalJobs).write(
            job: fixture.job, result: fixture.result, run: fixture.run,
            diagnostics: fixture.diagnostics
        )

        let library = try LibraryStore(root: currentRoot)
        #expect(try await library.items().map(\.jobID) == [fixture.job.jobID])
        let loaded = try await library.loadSource(jobID: fixture.job.jobID)
        #expect(loaded.localURL.standardizedFileURL == jobRoot.appending(path: fixture.job.source.file).standardizedFileURL)
        #expect(try await library.jobsRoot(jobID: fixture.job.jobID).standardizedFileURL == historicalJobs.standardizedFileURL)
        #expect(try await RunStore(jobsRoot: historicalJobs).history(jobID: fixture.job.jobID).count == 1)

        var metadata = try await library.metadata(jobID: fixture.job.jobID)
        metadata.title = "Renamed Historical"
        try await library.updateMetadata(metadata)
        #expect(try await library.metadata(jobID: fixture.job.jobID).title == "Renamed Historical")
        try await library.deleteRun(jobID: fixture.job.jobID, runID: fixture.run.runID)
        #expect(try await RunStore(jobsRoot: historicalJobs).history(jobID: fixture.job.jobID).isEmpty)
    }

    @Test func duplicateJobIdentityUsesSamePreferredRootForListingAndMutation() async throws {
        let container = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: container) }
        let currentRoot = container.appending(path: "ULTRANSC", directoryHint: .isDirectory)
        let currentJobs = currentRoot.appending(path: "Jobs", directoryHint: .isDirectory)
        let historicalJobs = container.appending(path: "Jobs", directoryHint: .isDirectory)
        let fixture = try makeRunFixture()

        for (jobs, title) in [(currentJobs, "Current"), (historicalJobs, "Historical")] {
            let jobRoot = jobs.appending(path: fixture.job.jobID, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: jobRoot, withIntermediateDirectories: true)
            try Data([0]).write(to: jobRoot.appending(path: fixture.job.source.file))
            try JSONFile.encode(fixture.job).write(to: jobRoot.appending(path: "job.json"), options: .atomic)
            try JSONFile.encode(ManagedSourceMetadata(
                jobID: fixture.job.jobID, title: title, origin: fixture.job.source.origin,
                createdAt: fixture.job.createdAt, durationMs: 1_000, audioBytes: 1
            )).write(to: jobRoot.appending(path: "source.json"), options: .atomic)
        }

        let library = try LibraryStore(root: currentRoot)
        let listed = try await library.items()
        #expect(listed.count == 1)
        #expect(listed[0].metadata.title == "Current")
        #expect(try await library.jobsRoot(jobID: fixture.job.jobID).standardizedFileURL == currentJobs.standardizedFileURL)

        var selectedMetadata = try await library.metadata(jobID: fixture.job.jobID)
        selectedMetadata.title = "Mutated Current"
        try await library.updateMetadata(selectedMetadata)

        let currentData = try Data(contentsOf: currentJobs.appending(path: "\(fixture.job.jobID)/source.json"))
        let historicalData = try Data(contentsOf: historicalJobs.appending(path: "\(fixture.job.jobID)/source.json"))
        #expect(try JSONDecoder().decode(ManagedSourceMetadata.self, from: currentData).title == "Mutated Current")
        #expect(try JSONDecoder().decode(ManagedSourceMetadata.self, from: historicalData).title == "Historical")
    }

    @Test func libraryReconstructsFiveHundredSourcesAndOneThousandRunsFromDisk() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try AppPaths(root: root)
        try FileManager.default.createDirectory(at: paths.jobs, withIntermediateDirectories: true)

        var firstJobID = ""
        var firstRunID = ""
        for sourceIndex in 0..<500 {
            let jobID = try UUIDv7.generate()
            if sourceIndex == 0 { firstJobID = jobID }
            let jobRoot = paths.jobs.appending(path: jobID, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: jobRoot, withIntermediateDirectories: true)
            try Data([0]).write(to: jobRoot.appending(path: "source.m4a"))
            let created = String(format: "2026-10-%02dT10:00:00Z", sourceIndex % 28 + 1)
            let job = TranscriptionJob(
                jobID: jobID, createdAt: created, language: "en-US",
                source: .init(
                    origin: sourceIndex.isMultiple(of: 2) ? "ipad_recorder" : "ipad_files",
                    file: "source.m4a", originalFilename: "Lecture \(sourceIndex).m4a",
                    bytes: 1, sha256: String(repeating: "a", count: 64), recordedAt: nil
                )
            )
            try JSONFile.encode(job).write(to: jobRoot.appending(path: "job.json"), options: .atomic)
            try JSONFile.encode(ManagedSourceMetadata(
                jobID: jobID, title: "Lecture \(sourceIndex)", origin: job.source.origin,
                createdAt: created, durationMs: 3_600_000, audioBytes: 1
            )).write(to: jobRoot.appending(path: "source.json"), options: .atomic)

            for runIndex in 0..<2 {
                let runID = try UUIDv7.generate()
                if sourceIndex == 0, runIndex == 0 { firstRunID = runID }
                let runRoot = jobRoot.appending(path: "runs/\(runID)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: runRoot, withIntermediateDirectories: true)
                let run = makeRun(runID: runID, jobID: jobID, status: runIndex == 0 ? .completed : .failed, createdAt: created)
                try JSONFile.encode(run).write(to: runRoot.appending(path: "run.json"), options: .atomic)
                if run.status == .completed { try Data("{}".utf8).write(to: runRoot.appending(path: "result.json")) }
            }
        }

        let store = try LibraryStore(root: root)
        let clock = ContinuousClock()
        let started = clock.now
        let items = try await store.items()
        let elapsed = started.duration(to: clock.now)
        #expect(items.count == 500)
        #expect(items.allSatisfy { $0.runCount == 2 })
        #expect(items.allSatisfy { $0.hasCompletedRun })
        #expect(elapsed < .seconds(10))

        try await store.deleteRun(jobID: firstJobID, runID: firstRunID)
        let rebuilt = try await store.items()
        #expect(rebuilt.first(where: { $0.jobID == firstJobID })?.runCount == 1)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func makeRunFixture() throws -> (
        job: TranscriptionJob, result: TranscriptionResult,
        run: RunMetadata, diagnostics: EngineOutputDocument
    ) {
        let jobID = try UUIDv7.generate()
        let runID = try UUIDv7.generate()
        let hash = String(repeating: "a", count: 64)
        let timestamp = "2026-10-05T10:00:00Z"
        let job = TranscriptionJob(
            jobID: jobID, createdAt: timestamp, language: "en-US",
            source: .init(origin: "ipad_files", file: "source.m4a", originalFilename: "Lecture.m4a", bytes: 1, sha256: hash, recordedAt: nil)
        )
        let result = TranscriptionResult(
            jobID: jobID, language: "en-US", engine: .init(id: "apple-speech", version: nil),
            source: .init(file: "source.m4a", durationMs: 1_000, bytes: 1, sha256: hash),
            segments: [.init(index: 0, startMs: 0, endMs: 1_000, text: "Test", confidence: nil)],
            metrics: .init(startedAt: timestamp, completedAt: timestamp, processingMs: 10)
        )
        let run = makeRun(runID: runID, jobID: jobID, status: .completed, createdAt: timestamp)
        let diagnostics = EngineOutputDocument(runID: runID, jobID: jobID, engineID: "apple-speech", results: [])
        return (job, result, run, diagnostics)
    }

    private func makeRun(runID: String, jobID: String, status: RunStatus, createdAt: String) -> RunMetadata {
        RunMetadata(
            runID: runID, jobID: jobID, status: status,
            engine: .init(id: "apple-speech", version: nil),
            configuration: .init(request: .init(language: "en-US", mode: .fast, academic: nil, vocabulary: [])),
            startedAt: createdAt, completedAt: createdAt,
            processingMs: 100, sourceDurationMs: 3_600_000, realTimeFactor: 0.00003,
            device: .init(model: "test", os: "test", lowPowerMode: false),
            thermal: .init(start: .nominal, peak: .nominal, end: .nominal, transitions: []),
            failure: status == .failed ? "fixture" : nil
        )
    }
}
