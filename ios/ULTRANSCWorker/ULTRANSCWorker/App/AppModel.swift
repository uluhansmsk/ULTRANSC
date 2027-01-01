import Foundation

/// Builds the app's storage once at launch and lets the user retry if that fails.
@MainActor
final class AppLauncher: ObservableObject {
    enum State {
        case ready(AppModel)
        case failed(String)
    }

    @Published private(set) var state: State

    init() { state = Self.launch() }
    func retry() { state = Self.launch() }

    private static func launch() -> State {
        do { return .ready(try AppModel()) }
        catch { return .failed(error.localizedDescription) }
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum Destination: Hashable { case record, library, settings }

    @Published var destination: Destination = .library
    @Published var detailNavigationID = UUID()
    @Published var library: [LibraryItem] = []
    @Published var legacyLibrary: [LegacyLibraryItem] = []
    @Published var intakeRecords: [IntakeRecord] = []
    @Published var pendingCount = 0
    @Published var recovered: [RecoveredRecording] = []
    @Published var isWorking = false
    @Published var notice: String?
    @Published var errorMessage: String?
    @Published var storage = StorageOverview(sourceCount: 0, audioBytes: 0, generatedBytes: 0)
    @Published var storageDiagnostics = StorageDiagnostics(roots: [], pendingImports: 0)
    @Published var accurateSetupRequested = false
    @Published var lastIndexReport: LibraryIndexReport?

    let preferences: PreferencesStore
    let transcription: LabViewModel
    let recorder: LectureRecorder
    let player = AudioPlayerController()
    private let importer = ManagedSourceImporter()
    private let libraryStore: LibraryStore
    private let pendingStore = PendingImportStore()
    private var reportedPendingFailures: Set<String> = []

    init() throws {
        preferences = PreferencesStore()
        transcription = try LabViewModel()
        recorder = try LectureRecorder()
        libraryStore = try LibraryStore()
        transcription.keepScreenAwake = preferences.preferences.keepScreenAwakeWhileTranscribing
        if let language = LabViewModel.LanguageChoice(rawValue: preferences.preferences.defaultLanguage) {
            transcription.language = language
        }
        transcription.mode = preferences.preferences.defaultMode
        transcription.selectedProfileID = preferences.preferences.defaultVocabularyProfileID
        transcription.onRunChanged = { [weak self] in
            Task { @MainActor in await self?.refresh() }
        }
        player.canStartPlayback = { [weak recorder] in
            guard let recorder else { return true }
            return ![.preparing, .recording, .paused, .interrupted, .stopping, .finalizing].contains(recorder.state)
        }
        recorder.onFinalized = { [weak self] _ in Task { await self?.adoptCompletedRecording() } }
        recorder.onFailed = { [weak self] in Task { await self?.refresh() } }
        Task { await refresh() }
    }

    func selectTopLevel(_ value: Destination) {
        // A top-level sidebar action always wins over an active Library detail
        // route. Search/filter state lives in LibraryScreen and is preserved.
        detailNavigationID = UUID()
        destination = value
    }

    func startRecording(title: String?, contextID: String?) async {
        recorder.recordAppContext(
            "record requested", playerPlaying: player.isPlaying,
            transcriptionActive: transcription.isTranscribing
        )
        guard !transcription.isTranscribing else {
            errorMessage = "Recording cannot start while transcription is active. Cancel or finish the run first."
            return
        }
        player.stop()
        recorder.recordAppContext(
            "playback stopped before record", playerPlaying: player.isPlaying,
            transcriptionActive: transcription.isTranscribing
        )
        await recorder.start(title: title, contextID: contextID)
    }

    func refresh() async {
        do {
            async let pending = pendingStore.count()
            let items = try await libraryStore.items()
            library = items
            legacyLibrary = await libraryStore.legacyItems()
            intakeRecords = (try? await importer.intakeRecords()) ?? []
            storage = StorageOverview(
                sourceCount: items.count,
                audioBytes: items.reduce(0) { $0 + Int64($1.metadata.audioBytes) },
                generatedBytes: items.reduce(0) { $0 + Int64($1.generatedBytes) }
            )
            pendingCount = (try? await pending) ?? 0
            storageDiagnostics = await libraryStore.storageDiagnostics(pendingImports: pendingCount)
            notice = await libraryStore.legacyStatus()
            recovered = await recorder.recoverableRecordings()
        } catch { errorMessage = error.localizedDescription }
    }

    func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isWorking = true; defer { isWorking = false }
        let failures = await ImportBatch.run(urls) { url in
            _ = try await importer.importFile(
                from: url, language: preferences.preferences.defaultLanguage
            ) { [weak self] record in
                Task { @MainActor in self?.updateIntake(record) }
            }
        }
        if failures.count < urls.count { selectTopLevel(.library) }
        await refresh()
        if let first = failures.first {
            errorMessage = failures.count == 1
                ? "\(first.item.lastPathComponent) couldn't be imported. The copied source was preserved when available. \(first.error.localizedDescription)"
                : "\(failures.count) of \(urls.count) files couldn't be imported. First problem, \(first.item.lastPathComponent): \(first.error.localizedDescription)"
        }
    }

    func openURL(_ url: URL) async {
        isWorking = true; defer { isWorking = false }
        do {
            _ = try await importer.openFile(from: url, language: preferences.preferences.defaultLanguage)
            selectTopLevel(.library)
            await refresh()
        } catch { errorMessage = error.localizedDescription }
    }

    func consumePendingImports() async {
        guard !isWorking else { return }
        isWorking = true; defer { isWorking = false }
        guard let entries = try? await pendingStore.pending() else { return }
        let failures = await ImportBatch.run(entries) { entry in
            _ = try await importer.adoptPendingImport(at: entry.1, descriptor: entry.0, language: preferences.preferences.defaultLanguage)
            try await pendingStore.remove(entry.0)
        }
        await refresh()
        // Failed files stay pending and are retried each time the app opens, so
        // only alert the first time each one fails.
        let new = failures.filter { reportedPendingFailures.insert($0.item.0.importID).inserted }
        if let first = new.first {
            errorMessage = "Shared file \(first.item.0.originalFilename) couldn't be added and is still pending. \(first.error.localizedDescription)"
        }
    }

    func retryIntake(_ record: IntakeRecord) async {
        isWorking = true; defer { isWorking = false }
        do {
            _ = try await importer.retryIntake(record, language: preferences.preferences.defaultLanguage) { [weak self] value in
                Task { @MainActor in self?.updateIntake(value) }
            }
            await refresh()
        } catch { errorMessage = "Retry failed. \(error.localizedDescription)"; await refresh() }
    }

    func removeIntake(_ record: IntakeRecord) async {
        do { try await importer.removeIntake(record); await refresh() }
        catch { errorMessage = error.localizedDescription }
    }

    private func updateIntake(_ record: IntakeRecord) {
        intakeRecords.removeAll { $0.id == record.id }
        if record.stage != .ready { intakeRecords.insert(record, at: 0) }
    }

    func adoptCompletedRecording() async {
        guard let value = recorder.finalized else { return }
        isWorking = true; defer { isWorking = false }
        do {
            let context = preferences.contexts.first { $0.id == value.session.contextID }
            let source = try await importer.adoptRecording(
                at: value.audioURL, language: context?.language ?? preferences.preferences.defaultLanguage,
                startedAt: value.session.startedAt, title: value.session.title,
                contextID: value.session.contextID
            )
            if var metadata = try? await libraryStore.metadata(jobID: source.jobID), let context {
                metadata.vocabularyProfileID = context.vocabularyProfileID
                metadata.professor = context.professor
                try? await libraryStore.updateMetadata(metadata)
            }
            recorder.clearFinalizedSession(value)
            recorder.reset()
            await refresh()
            if preferences.preferences.autoTranscribeRecordings {
                if let context { transcription.selectedProfileID = context.vocabularyProfileID }
                await transcribe(jobID: source.jobID, preset: preferences.preferences.defaultPreset)
            }
            selectTopLevel(.library)
        } catch { errorMessage = "Your recording is preserved, but it could not be added to the library. \(error.localizedDescription)" }
    }

    func keepRecovered(_ value: RecoveredRecording, transcribeAfterAdoption: Bool = false) async {
        isWorking = true; defer { isWorking = false }
        do {
            let context = preferences.contexts.first { $0.id == value.session.contextID }
            let source = try await importer.adoptRecording(
                at: value.audioURL, language: context?.language ?? preferences.preferences.defaultLanguage,
                startedAt: value.session.startedAt, title: value.session.title,
                contextID: value.session.contextID
            )
            try? recorder.discardRecovered(value)
            await refresh()
            selectTopLevel(.library)
            if transcribeAfterAdoption { await transcribe(jobID: source.jobID, preset: preferences.preferences.defaultPreset) }
        } catch { errorMessage = "The recovered audio remains safe. \(error.localizedDescription)" }
    }

    func deleteRecovered(_ value: RecoveredRecording) async {
        do { try recorder.discardRecovered(value); await refresh() }
        catch { errorMessage = error.localizedDescription }
    }

    func loadSource(jobID: String) async -> ImportedSource? {
        do { return try await libraryStore.loadSource(jobID: jobID) }
        catch { errorMessage = error.localizedDescription; return nil }
    }

    func loadMetadata(jobID: String) async -> ManagedSourceMetadata? {
        do { return try await libraryStore.metadata(jobID: jobID) }
        catch { errorMessage = error.localizedDescription; return nil }
    }

    func runHistory(jobID: String) async -> [RunHistoryItem] {
        guard let jobsRoot = try? await libraryStore.jobsRoot(jobID: jobID) else { return [] }
        return (try? await RunStore(jobsRoot: jobsRoot).history(jobID: jobID, includeResults: true)) ?? []
    }

    func transcribe(jobID: String, preset: TranscriptionPreset, explicitChoice: Bool = false) async {
        guard !transcription.isTranscribing else {
            errorMessage = "Another transcription is already running."
            return
        }
        guard ![.preparing, .recording, .paused, .interrupted, .stopping, .finalizing].contains(recorder.state) else {
            errorMessage = "Transcription cannot start while a recording is active. Stop and preserve the recording first."
            return
        }
        if let language = await loadSource(jobID: jobID)?.job.language, !preset.supports(language: language) {
            errorMessage = "\(preset.title) currently works with English only. This audio is set to another language, so use Fast instead."
            return
        }
        await transcription.refreshWhisperModels()
        let availability = transcription.availability(for: preset)
        guard availability.isAvailable else {
            accurateSetupRequested = true
            return
        }
        guard let source = await loadSource(jobID: jobID) else { return }
        if explicitChoice { preferences.update(\.lastExplicitPreset, to: Optional(preset)) }
        transcription.mode = preset.mode
        transcription.keepScreenAwake = preferences.preferences.keepScreenAwakeWhileTranscribing
        if let metadata = try? await libraryStore.metadata(jobID: jobID), let profile = metadata.vocabularyProfileID {
            transcription.selectedProfileID = profile
        }
        transcription.selectSource(source)
        transcription.start(preset: preset)
    }

    func retryRun(jobID: String, run: RunMetadata) async {
        if let preset = TranscriptionPreset.inferred(from: run.configuration) {
            await transcribe(jobID: jobID, preset: preset, explicitChoice: true)
            return
        }
        guard let source = await loadSource(jobID: jobID) else { return }
        transcription.mode = TranscriptionMode(rawValue: run.configuration.mode) ?? .fast
        transcription.selectSource(source)
        transcription.start()
    }

    func transcribeExperimentalWhisper(jobID: String) async {
        guard let source = await loadSource(jobID: jobID) else { return }
        transcription.mode = .whisperSmall
        transcription.keepScreenAwake = preferences.preferences.keepScreenAwakeWhileTranscribing
        transcription.selectSource(source)
        transcription.start()
    }

    func updateMetadata(_ metadata: ManagedSourceMetadata) async {
        do { try await libraryStore.updateMetadata(metadata); await refresh() }
        catch { errorMessage = error.localizedDescription }
    }

    func deleteRun(jobID: String, runID: String) async {
        guard transcription.activeJobID != jobID else {
            errorMessage = "Cancel the active transcription before deleting one of this source's runs."
            return
        }
        do { try await libraryStore.deleteRun(jobID: jobID, runID: runID); await refresh() }
        catch { errorMessage = error.localizedDescription }
    }

    func deleteSource(jobID: String) async {
        guard transcription.activeJobID != jobID else {
            errorMessage = "Cancel the active transcription before deleting this source. The audio remains unchanged."
            return
        }
        do { player.stop(); try await libraryStore.deleteSource(jobID: jobID); await refresh() }
        catch { errorMessage = error.localizedDescription }
    }

    func adoptLegacy(_ item: LegacyLibraryItem) async {
        isWorking = true; defer { isWorking = false }
        do {
            let audio = item.audioURL ?? legacyLibrary.first {
                $0.kind == .legacyImport && $0.directoryURL.lastPathComponent == item.directoryURL.lastPathComponent
            }?.audioURL
            if let audio {
                _ = try await importer.adoptLegacyImport(
                    at: audio, language: preferences.preferences.defaultLanguage, title: item.title
                )
            }
            _ = try await libraryStore.markLegacyAdopted(item)
            await refresh()
        } catch { errorMessage = "The legacy item was preserved, but adoption failed. \(error.localizedDescription)" }
    }

    func rebuildLibraryIndex() async {
        do { lastIndexReport = try await libraryStore.rebuildIndex(); await refresh() }
        catch { errorMessage = "Library rebuild failed. \(error.localizedDescription)" }
    }
}
