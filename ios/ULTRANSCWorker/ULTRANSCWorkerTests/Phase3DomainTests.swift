import AVFoundation
import Foundation
import Testing
@testable import ULTRANSCContract

struct Phase3DomainTests {
    @Test func determinateProgressIsAlwaysInRangeAndFinite() {
        #expect(SafeProgress(value: -4, total: 10) == SafeProgress(value: 0, total: 10))
        #expect(SafeProgress(value: 14, total: 10) == SafeProgress(value: 10, total: 10))
        #expect(SafeProgress(value: 4, total: 0) == SafeProgress(value: 1, total: 1))
        #expect(SafeProgress(value: .nan, total: 10) == SafeProgress(value: 0, total: 10))
        #expect(SafeProgress(value: .infinity, total: .infinity) == SafeProgress(value: 0, total: 1))
        #expect(SafeProgress.fraction(1.02) == SafeProgress(value: 1, total: 1))
    }

    @Test func recordingHealthPolicyWarnsBeforeStorageFailureAndDetectsStalledWrites() {
        let policy = RecordingHealthPolicy(
            warningCapacityBytes: 1_000,
            criticalCapacityBytes: 250,
            stalledWriteInterval: 30
        )
        #expect(policy.storageStatus(availableBytes: 2_000) == .healthy)
        #expect(policy.storageStatus(availableBytes: 800) == .warning)
        #expect(policy.storageStatus(availableBytes: 200) == .critical)
        #expect(!policy.canStart(availableBytes: 200))

        let now = Date(timeIntervalSince1970: 100)
        let stalled = policy.health(
            now: now, fileExists: true, fileBytes: 1_024, availableBytes: 2_000,
            lastGrowthAt: Date(timeIntervalSince1970: 60), expectsGrowth: true,
            audioSessionActive: true, route: "iPad Microphone"
        )
        #expect(stalled.status == .critical)
        #expect(!stalled.fileIsGrowing)
        let paused = policy.health(
            now: now, fileExists: true, fileBytes: 1_024, availableBytes: 2_000,
            lastGrowthAt: Date(timeIntervalSince1970: 60), expectsGrowth: false,
            audioSessionActive: true, route: "iPad Microphone"
        )
        #expect(paused.status == .healthy)
    }

    @Test func storageCapacityFallsBackWhenImportantUsageBudgetIsZero() {
        #expect(RecordingCapacity.resolved(importantUsageBytes: 0, generalAvailableBytes: 12_000_000_000) == 12_000_000_000)
        #expect(RecordingCapacity.resolved(importantUsageBytes: 8_000_000_000, generalAvailableBytes: 12_000_000_000) == 8_000_000_000)
        #expect(RecordingCapacity.resolved(importantUsageBytes: nil, generalAvailableBytes: nil) == nil)
    }

    @Test(arguments: [44_100.0, 48_000.0])
    func recorderUsesActiveRouteSampleRate(_ sampleRate: Double) throws {
        let plan = try RecorderSettingsPlan(activeSampleRate: sampleRate, activeInputChannels: 2)
        #expect(plan.sampleRate == sampleRate)
        #expect(plan.channels == 1)
        #expect(plan.settings(minimal: false)[AVSampleRateKey] as? Double == sampleRate)
        #expect(plan.settings(minimal: false)[AVEncoderBitRateKey] as? Int == 96_000)
        #expect(plan.settings(minimal: true)[AVEncoderBitRateKey] == nil)
        #expect(plan.settings(minimal: true)[AVEncoderAudioQualityKey] == nil)
        #expect(plan.settings(minimal: false)[AVEncoderBitRateStrategyKey] == nil)
    }

    @Test func recorderDestinationAndBooleanFailuresAreStageSpecific() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(throws: RecorderConfigurationError.self) { try RecorderDestinationValidator.validate(root.appending(path: "recording.wav")) }
        let target = root.appending(path: "recording.m4a")
        try Data("old".utf8).write(to: target)
        try RecorderDestinationValidator.validate(target)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(throws: RecorderConfigurationError.prepareReturnedFalse) { try RecorderStartValidator.validate(prepareSucceeded: false, recordSucceeded: true) }
        #expect(throws: RecorderConfigurationError.recordReturnedFalse) { try RecorderStartValidator.validate(prepareSucceeded: true, recordSucceeded: false) }
        let diagnostic = RecorderDiagnostic(stage: .prepareToRecord, osStatus: -50, message: "bad parameter")
        #expect(diagnostic.technicalSummary.contains("prepareToRecord"))
        #expect(diagnostic.technicalSummary.contains("-50"))
    }

    @Test func recorderInterruptionValuesDecodeFoundationNumbers() {
        #expect(RecorderNotificationParser.unsigned(NSNumber(value: 1)) == 1)
        #expect(RecorderNotificationParser.unsigned(UInt(2)) == 2)
        #expect(RecorderNotificationParser.unsigned(nil) == nil)
    }

    @Test func recorderStateMachineAcceptsOnlySafeTransitions() {
        #expect(RecorderState.idle.canTransition(to: .preparing))
        #expect(!RecorderState.idle.canTransition(to: .recording))
        #expect(RecorderState.recording.canTransition(to: .paused))
        #expect(RecorderState.paused.canTransition(to: .recording))
        #expect(RecorderState.recording.canTransition(to: .interrupted))
        #expect(RecorderState.interrupted.canTransition(to: .paused))
        #expect(RecorderState.stopping.canTransition(to: .finalizing))
        #expect(RecorderState.finalizing.canTransition(to: .completed))
    }

    @Test func interruptionNeverRestartsARecordingTheUserPaused() {
        #expect(InterruptionRecovery.decide(stateBeforeInterruption: .recording, systemSuggestsResume: true) == .resume)
        #expect(InterruptionRecovery.decide(stateBeforeInterruption: .recording, systemSuggestsResume: false) == .stayPaused)
        #expect(InterruptionRecovery.decide(stateBeforeInterruption: .paused, systemSuggestsResume: true) == .stayPaused)
    }

    @Test func oneFailedImportDoesNotBlockTheRest() async {
        struct Broken: Error {}
        var finished: [Int] = []
        let failures = await ImportBatch.run([1, 2, 3]) { value in
            if value == 1 { throw Broken() }
            finished.append(value)
        }
        #expect(finished == [2, 3])
        #expect(failures.map(\.item) == [1])
    }

    @Test func accurateSupportsEnglishOnly() {
        #expect(TranscriptionPreset.accurate.supports(language: "en-US"))
        #expect(!TranscriptionPreset.accurate.supports(language: "it-IT"))
        #expect(TranscriptionPreset.fast.supports(language: "it-IT"))
        #expect(TranscriptionPreset.academic.supports(language: "it-IT"))
    }

    @Test func unusableStorageThrowsInsteadOfCrashing() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data([0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: Error.self) { _ = try LibraryStore(root: file) }
        #expect(throws: Error.self) { _ = try WhisperModelStore(root: file) }
    }

    @Test func recordingSessionPersistsRecoveryInformationAndEvents() throws {
        var value = ActiveRecordingSession(
            sessionID: "session", startedAt: "2026-10-04T10:00:00Z",
            temporaryFilename: "recording.m4a", state: .recording,
            inputName: "iPad Microphone", contextID: "ma2", title: "Analysis"
        )
        value.elapsedMs = 7_000
        value.lastCheckpoint = "2026-10-04T10:00:07Z"
        value.recordingBackend = .stableAudioRecorder
        value.currentFile = "recording.m4a"
        value.fileBytes = 12_345
        value.availableCapacityBytes = 1_000_000
        value.audioSessionActive = true
        value.events.append(.init(at: "2026-10-04T10:00:07Z", kind: .paused, detail: nil))
        let decoded = try JSONDecoder().decode(ActiveRecordingSession.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
        #expect(decoded.temporaryFilename == "recording.m4a")
        #expect(decoded.recordingBackend == .stableAudioRecorder)
        #expect(decoded.fileBytes == 12_345)
    }

    @Test func oldRecordingCheckpointWithoutSafetyFieldsStillDecodes() throws {
        let json = Data("""
        {"schema":"ultransc.recording-session","version":1,"session_id":"old","started_at":"2026-10-04T10:00:00Z","temporary_filename":"recording.m4a","state":"recording","elapsed_ms":1000,"input_name":"iPad Microphone","events":[]}
        """.utf8)
        let decoded = try JSONDecoder().decode(ActiveRecordingSession.self, from: json)
        #expect(decoded.sessionID == "old")
        #expect(decoded.lastCheckpoint == nil)
        #expect(decoded.recordingBackend == nil)
    }

    @Test func preferencesAndContextsRoundTrip() throws {
        var preferences = AppPreferences()
        preferences.autoTranscribeRecordings = true
        preferences.automaticTranscriptionChoice = .ask
        preferences.keepScreenAwakeWhileTranscribing = false
        #expect(try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(preferences)) == preferences)
        let context = SavedContext(id: "ma2", name: "Analysis", language: "en-US", preferredMode: .academic, vocabularyProfileID: "mathematical-analysis", professor: "Ada", titlePrefix: "MA2")
        #expect(try JSONDecoder().decode(SavedContext.self, from: JSONEncoder().encode(context)) == context)
    }

    @Test @MainActor func preferencesPersistAndFastIsTheBackwardCompatibleDefault() throws {
        let name = "ultransc-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferencesStore(defaults: defaults)
        #expect(store.preferences.defaultMode == .fast)
        #expect(store.preferences.automaticTranscriptionChoice == .useDefault)
        store.update(\.autoTranscribeRecordings, to: true)
        store.update(\.defaultLanguage, to: "it-IT")
        let reloaded = PreferencesStore(defaults: defaults)
        #expect(reloaded.preferences.autoTranscribeRecordings)
        #expect(reloaded.preferences.defaultLanguage == "it-IT")

        let oldData = Data("{\"default_language\":\"en-US\",\"default_mode\":\"fast\"}".utf8)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: oldData)
        #expect(decoded.defaultMode == .fast)
        #expect(decoded.automaticTranscriptionChoice == .useDefault)
        #expect(decoded.defaultContextID == "general")
    }

    @Test @MainActor func accurateDefaultPersistsAndExperimentalOptionsDoNotMutateIt() throws {
        let name = "ultransc-preset-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferencesStore(defaults: defaults)
        store.update(\.defaultPreset, to: .accurate)
        store.update(\.lastExplicitPreset, to: Optional(.academic))

        var experimental = WhisperOptions(
            modelID: .smallEnglish, backend: .cpuDiagnostic,
            useVocabularyPrompt: true, flashAttention: false,
            carryPreviousContext: true, vadEnabled: false
        )
        experimental = WhisperOptions(
            modelID: experimental.modelID, backend: .metal,
            useVocabularyPrompt: false, flashAttention: true,
            carryPreviousContext: false, vadEnabled: true
        )
        #expect(experimental.experimentID == "W3")

        let reloaded = PreferencesStore(defaults: defaults)
        #expect(reloaded.preferences.defaultPreset == .accurate)
        #expect(reloaded.preferences.lastExplicitPreset == .academic)
    }

    @Test func transcriptPositionMapsToSeekAndActiveSegment() {
        let segments = [
            TranscriptSegment(index: 0, startMs: 1_000, endMs: 2_000, text: "One", confidence: nil),
            TranscriptSegment(index: 1, startMs: 3_000, endMs: 4_000, text: "Two", confidence: nil)
        ]
        #expect(TranscriptNavigation.seekSeconds(for: segments[1]) == 3)
        #expect(TranscriptNavigation.activeSegmentIndex(at: 1.5, segments: segments) == 0)
        #expect(TranscriptNavigation.activeSegmentIndex(at: 2.5, segments: segments) == nil)
        #expect(TranscriptNavigation.activeSegmentIndex(at: 3.2, segments: segments) == 1)
    }

    @Test func pendingImportStoreEnumeratesAndRemovesSafely() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "PendingImports/import", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = PendingImportDescriptor(importID: "import", createdAt: "2026-10-04T10:00:00Z", filename: "audio.m4a", originalFilename: "Lecture.m4a")
        try JSONFile.encode(descriptor).write(to: directory.appending(path: "pending.json"))
        try Data("audio".utf8).write(to: directory.appending(path: "audio.m4a"))
        let store = PendingImportStore(groupRoot: root)
        #expect(try await store.pending().map(\.0) == [descriptor])
        try await store.remove(descriptor)
        #expect(try await store.count() == 0)
    }

    @Test func pendingImportStoreRejectsUnsafeDescriptorPaths() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "PendingImports/import", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = PendingImportDescriptor(
            importID: "../outside", createdAt: "2026-10-04T10:00:00Z",
            filename: "../audio.m4a", originalFilename: "Lecture.m4a"
        )
        try JSONFile.encode(descriptor).write(to: directory.appending(path: "pending.json"))

        let store = PendingImportStore(groupRoot: root)
        #expect(try await store.pending().isEmpty)
        await #expect(throws: Error.self) { try await store.remove(descriptor) }
    }

    @Test func libraryEnumeratesSortsAndDeletesRunsWithoutAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try AppPaths(root: root)
        try FileManager.default.createDirectory(at: paths.jobs, withIntermediateDirectories: true)
        let jobID = try UUIDv7.generate()
        let runID = try UUIDv7.generate()
        let jobRoot = paths.jobs.appending(path: jobID, directoryHint: .isDirectory)
        let runRoot = jobRoot.appending(path: "runs/\(runID)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runRoot, withIntermediateDirectories: true)
        let source = jobRoot.appending(path: "source.m4a")
        try Data("audio".utf8).write(to: source)
        let job = TranscriptionJob(jobID: jobID, createdAt: "2026-10-04T10:00:00Z", language: "en-US", source: .init(origin: "ipad_recorder", file: "source.m4a", originalFilename: "Lecture.m4a", bytes: 5, sha256: String(repeating: "a", count: 64), recordedAt: nil))
        try JSONFile.encode(job).write(to: jobRoot.appending(path: "job.json"))
        try JSONFile.encode(ManagedSourceMetadata(jobID: jobID, title: "Lecture", origin: "ipad_recorder", createdAt: job.createdAt, durationMs: 60_000, audioBytes: 5)).write(to: jobRoot.appending(path: "source.json"))
        let request = TranscriptionRequest(language: "en-US", mode: .fast, academic: nil, vocabulary: [])
        let run = RunMetadata(runID: runID, jobID: jobID, status: .completed, engine: .init(id: "apple-speech", version: nil), configuration: .init(request: request), startedAt: job.createdAt, completedAt: job.createdAt, processingMs: 100, sourceDurationMs: 60_000, realTimeFactor: 0.001, device: .init(model: "iPad", os: "iPadOS", lowPowerMode: false), thermal: .init(start: .nominal, peak: .nominal, end: .nominal, transitions: []), failure: nil)
        try JSONFile.encode(run).write(to: runRoot.appending(path: "run.json"))
        let store = try LibraryStore(root: root)
        #expect(try await store.items().first?.runCount == 1)
        try await store.deleteRun(jobID: jobID, runID: runID)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try await store.items().first?.runCount == 0)
    }

    @Test func filesRecorderAndShareIntakeConvergeAndDedupe() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try #require(Bundle.module.url(forResource: "duration", withExtension: "m4a"))
        let firstInput = root.appending(path: "lecture.m4a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: firstInput)
        let importer = ManagedSourceImporter(root: root)
        let files = try await importer.importFile(from: firstInput, language: "en-US")
        #expect(files.job.source.origin == ManagedSourceOrigin.ipadFiles.rawValue)

        let duplicate = root.appending(path: "duplicate.m4a")
        try FileManager.default.copyItem(at: fixture, to: duplicate)
        let deduped = try await importer.adoptRecording(at: duplicate, language: "en-US", startedAt: "2026-10-04T10:00:00Z", title: nil, contextID: nil)
        #expect(deduped.jobID == files.jobID)
        #expect(!FileManager.default.fileExists(atPath: duplicate.path))

        let distinctRoot = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: distinctRoot) }
        try FileManager.default.createDirectory(at: distinctRoot, withIntermediateDirectories: true)
        let sharedInput = distinctRoot.appending(path: "shared.m4a")
        try FileManager.default.copyItem(at: fixture, to: sharedInput)
        let sharedImporter = ManagedSourceImporter(root: distinctRoot.appending(path: "App"))
        let descriptor = PendingImportDescriptor(importID: "pending", createdAt: "2026-10-04T10:00:00Z", filename: "shared.m4a", originalFilename: "Voice Memo.m4a")
        let shared = try await sharedImporter.adoptPendingImport(at: sharedInput, descriptor: descriptor, language: "en-US")
        #expect(shared.job.source.origin == ManagedSourceOrigin.ipadShare.rawValue)
        #expect(shared.job.source.originalFilename == "Voice Memo.m4a")
    }

    @Test func filesImportTransitionsToReadyWithoutSharePendingIndirection() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = try #require(Bundle.module.url(forResource: "duration", withExtension: "m4a"))
        let input = root.appending(path: "physics.m4a")
        try FileManager.default.copyItem(at: fixture, to: input)
        let collector = IntakeStageCollector()
        let importer = ManagedSourceImporter(root: root.appending(path: "Store"))
        let source = try await importer.importFile(from: input, language: "en-US") { record in
            Task { await collector.append(record.stage) }
        }
        try await Task.sleep(for: .milliseconds(50))
        let stages = await collector.values
        #expect(stages.first == .queued)
        #expect(stages.contains(.copying))
        #expect(stages.contains(.hashing))
        #expect(stages.contains(.deduplicating))
        #expect(stages.contains(.inspecting))
        #expect(stages.contains(.creatingJob))
        #expect(stages.last == .ready)
        #expect(source.job.source.origin == ManagedSourceOrigin.ipadFiles.rawValue)
        #expect(try await importer.intakeRecords().isEmpty)
    }

    @Test func failedAndInterruptedIntakesNeverRemainPendingForever() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let importer = ManagedSourceImporter(root: root)
        let missing = root.appending(path: "missing.m4a")
        do {
            _ = try await importer.importFile(from: missing, language: "en-US")
            Issue.record("Missing input should fail")
        } catch {}
        #expect(try await importer.intakeRecords().first?.stage == .failed)

        let staging = root.appending(path: "Staging/stale", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var stale = IntakeRecord(importID: "stale", mechanism: ManagedSourceOrigin.ipadFiles.rawValue, originalFilename: "lecture.m4a", now: Date(timeIntervalSince1970: 0))
        stale.transition(to: .hashing, now: Date(timeIntervalSince1970: 0))
        try JSONFile.encode(stale).write(to: staging.appending(path: "intake.json"))
        let records = try await importer.intakeRecords(staleAfter: 5, now: Date(timeIntervalSince1970: 100))
        #expect(records.first(where: { $0.importID == "stale" })?.stage == .interrupted)
    }

    @Test func legacyAndCurrentLayoutsAreVisibleAndRebuildIsIdempotent() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try AppPaths(root: root)
        let jobID = try UUIDv7.generate()
        let jobRoot = paths.jobs.appending(path: jobID, directoryHint: .isDirectory)
        let runRoot = jobRoot.appending(path: "runs/legacy-run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runRoot, withIntermediateDirectories: true)
        let job = TranscriptionJob(jobID: jobID, createdAt: "2026-10-04T10:00:00Z", language: "en-US", source: .init(origin: "ipad_files", file: "source.m4a", originalFilename: "Physics II.m4a", bytes: 5, sha256: String(repeating: "a", count: 64), recordedAt: nil))
        try Data("audio".utf8).write(to: jobRoot.appending(path: "source.m4a"))
        try JSONFile.encode(job).write(to: jobRoot.appending(path: "job.json"))
        let result = TranscriptionResult(jobID: jobID, language: "en-US", engine: .init(id: "apple-speech", version: nil), source: .init(file: "source.m4a", durationMs: 5_081_000, bytes: 5, sha256: String(repeating: "a", count: 64)), segments: [], metrics: .init(startedAt: "2026-10-04T10:00:00Z", completedAt: "2026-10-04T10:01:00Z", processingMs: 60_000))
        try JSONFile.encode(result).write(to: runRoot.appending(path: "result.json"))

        let legacyImport = paths.legacyImports.appending(path: "old-import", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacyImport, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: legacyImport.appending(path: "source.m4a"))
        let legacyBundle = paths.legacyBundles.appending(path: jobID, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacyBundle, withIntermediateDirectories: true)
        try JSONFile.encode(job).write(to: legacyBundle.appending(path: "job.json"))
        try JSONFile.encode(result).write(to: legacyBundle.appending(path: "result.json"))
        let malformed = paths.legacyBundles.appending(path: "malformed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: malformed, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: malformed.appending(path: "result.json"))

        let store = try LibraryStore(root: root)
        let items = try await store.items()
        #expect(items.count == 1)
        #expect(items[0].runCount == 0)
        #expect(items[0].metadata.durationMs == 5_081_000)
        #expect(await store.legacyItems().count == 3)
        let first = try await store.rebuildIndex()
        let second = try await store.rebuildIndex()
        #expect(first == second)
        #expect(first.sources == 1)
        #expect(first.malformedEntries == 1)
    }
}

private actor IntakeStageCollector {
    private(set) var values: [IntakeStage] = []
    func append(_ value: IntakeStage) { values.append(value) }
}
