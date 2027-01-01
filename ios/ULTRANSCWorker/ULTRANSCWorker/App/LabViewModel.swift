import Foundation
import Speech
import UIKit

@MainActor
final class LabViewModel: ObservableObject {
    enum LanguageChoice: String, CaseIterable, Identifiable {
        case english = "en-US"
        case italian = "it-IT"
        var id: String { rawValue }
        var title: String { self == .english ? "English" : "Italian" }
    }

    @Published var selectedSource: ImportedSource?
    @Published var language: LanguageChoice = .english
    @Published var mode: TranscriptionMode = .fast
    @Published var academic = AcademicOptions()
    @Published var selectedProfileID = VocabularyProfile.general.id
    @Published var status = "Choose an audio file to begin."
    @Published var finalizedAudioMs = 0
    @Published var elapsedMs = 0
    @Published var assetDownloadFraction: Double?
    @Published var isImporting = false
    @Published var isTranscribing = false
    @Published var completedBundle: CompletedBundle?
    @Published var history: [RunHistoryItem] = []
    @Published var errorMessage: String?
    @Published var vocabularyWarning: String?
    @Published var thermalLevel: ThermalLevel = .nominal
    @Published var thermalWarning: String?
    @Published var whisperBackend: WhisperBackend = .metal
    @Published var whisperUseVocabularyPrompt = false
    @Published var whisperFlashAttention = true
    // W1 is the conservative model-free Whisper starting point. W0 remains
    // available in Engine Lab for comparison but is known to collapse long-form.
    @Published var whisperCarryPreviousContext = false
    @Published var whisperVADEnabled = false
    @Published var whisperMaxTextContext: Int?
    @Published var whisperModels: [WhisperModelStatus] = []
    @Published var whisperVADModel: WhisperVADModelStatus?
    @Published var whisperModelTestStatus: String?
    @Published var whisperModelTestLogs: [WhisperLogEntry] = []
    @Published var isTestingWhisperModel = false
    var keepScreenAwake = true
    var onRunChanged: (() -> Void)?

    let profiles = VocabularyProfile.builtIns
    private let importer = ManagedSourceImporter()
    private let fastEngine = AppleSpeechEngine()
    private let academicEngine = AppleDictationEngine()
    private let whisperModelStore: WhisperModelStore
    private let whisperEngine: WhisperCppEngine
    private let thermal = ThermalMonitor()
    private var transcriptionTask: Task<Void, Never>?
    private var elapsedTask: Task<Void, Never>?

    init() throws {
        let modelStore = try WhisperModelStore()
        whisperModelStore = modelStore
        whisperEngine = WhisperCppEngine(modelStore: modelStore)
        thermal.onChange = { [weak self] level in
            self?.thermalLevel = level
            if level == .critical {
                self?.thermalWarning = "The iPad reports a critical thermal state. Let it cool; cancel if transcription does not finish promptly."
            }
        }
        Task { await refreshWhisperModels() }
    }

    var selectedProfile: VocabularyProfile {
        profiles.first(where: { $0.id == selectedProfileID }) ?? .general
    }

    var canChangeLanguage: Bool { selectedSource == nil && !isImporting && !isTranscribing }
    var activeJobID: String? { isTranscribing ? selectedSource?.jobID : nil }

    func availability(for preset: TranscriptionPreset) -> TranscriptionPresetAvailability {
        guard preset == .accurate else { return .available }
        guard whisperModels.first(where: { $0.model.id == .smallEnglish })?.installed == true else {
            return .needsWhisperModel
        }
        guard whisperVADModel?.installed == true else { return .needsVADModel }
        return .available
    }

    func importSelection(_ url: URL) {
        guard !isTranscribing else { return }
        isImporting = true
        errorMessage = nil
        completedBundle = nil
        history = []
        status = "Copying audio into managed storage…"
        Task {
            do {
                let imported = try await importer.importFile(from: url, language: language.rawValue)
                selectedSource = imported
                if let storedLanguage = LanguageChoice(rawValue: imported.job.language) { language = storedLanguage }
                status = "Ready to transcribe."
                await loadHistory()
            } catch {
                selectedSource = nil
                show(error)
            }
            isImporting = false
        }
    }

    func selectSource(_ source: ImportedSource) {
        guard !isTranscribing else { return }
        selectedSource = source
        if let storedLanguage = LanguageChoice(rawValue: source.job.language) { language = storedLanguage }
        completedBundle = nil
        status = "Ready to transcribe."
        Task { await loadHistory() }
    }

    func start(preset: TranscriptionPreset? = nil) {
        guard let source = selectedSource, !isTranscribing else { return }
        guard ProcessInfo.processInfo.thermalState != .critical else {
            thermalWarning = "The iPad is already in a critical thermal state. Let it cool before starting another run."
            return
        }
        let runID: String
        do { runID = try UUIDv7.generate() }
        catch { show(error); return }

        let effectiveMode = preset?.mode ?? mode
        mode = effectiveMode
        let normalized = selectedProfile.normalized()
        vocabularyWarning = normalized.discardedCount > 0
            ? "\(normalized.discardedCount) duplicate, empty, or over-limit vocabulary item(s) were omitted."
            : (normalized.hasLongPhrases ? "Some phrases exceed Apple's recommended one or two words." : nil)
        academic.vocabularyProfileID = selectedProfile.id
        let whisperModelID: WhisperModelID? = switch effectiveMode {
        case .whisperSmall: .smallEnglish
        case .whisperMedium: .mediumEnglish
        default: nil
        }
        let whisperOptions: WhisperOptions? = if preset == .accurate {
            .accurate
        } else {
            whisperModelID.map {
                WhisperOptions(
                    modelID: $0, backend: whisperBackend,
                    useVocabularyPrompt: whisperUseVocabularyPrompt,
                    flashAttention: whisperFlashAttention,
                    carryPreviousContext: whisperCarryPreviousContext,
                    vadEnabled: whisperVADEnabled,
                    maxTextContext: whisperMaxTextContext
                )
            }
        }
        let request = TranscriptionRequest(
            language: source.job.language, mode: effectiveMode,
            academic: effectiveMode == .academic ? academic : nil,
            vocabulary: effectiveMode == .academic || (effectiveMode.isWhisper && preset == nil && whisperUseVocabularyPrompt) ? normalized.terms : [],
            whisper: whisperOptions,
            sourceDurationMs: source.durationMs,
            presetID: preset?.rawValue
        )
        let engine: any TranscriptionEngine = switch effectiveMode {
        case .fast: fastEngine
        case .academic: academicEngine
        case .whisperSmall, .whisperMedium: whisperEngine
        }
        let runStore = RunStore(
            jobsRoot: source.localURL.deletingLastPathComponent().deletingLastPathComponent()
        )

        errorMessage = nil
        thermalWarning = nil
        completedBundle = nil
        finalizedAudioMs = 0
        elapsedMs = 0
        assetDownloadFraction = nil
        isTranscribing = true
        status = "Checking Speech access…"
        let previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
        if keepScreenAwake { UIApplication.shared.isIdleTimerDisabled = true }
        thermal.begin()

        transcriptionTask = Task {
            let started = Date()
            var whisperReachedResultPublish = false
            beginElapsedUpdates(from: started)
            defer {
                UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
                elapsedTask?.cancel()
                elapsedTask = nil
                isTranscribing = false
                transcriptionTask = nil
            }
            do {
                if !request.mode.isWhisper { try await requestSpeechAuthorization() }
                let transcript = try await engine.transcribe(audioURL: source.localURL, request: request) { [weak self] update in
                    Task { @MainActor in self?.apply(update, mode: request.mode) }
                }
                whisperReachedResultPublish = request.mode.isWhisper
                try Task.checkCancellation()
                let analyzedEnd = transcript.segments.map { Int(($0.endSeconds * 1_000).rounded()) }.max() ?? 0
                let sourceDuration = MediaDuration.resolved(containerMs: source.durationMs, analyzedEndMs: analyzedEnd)
                let nativeSegments = transcript.segments
                let segments = try await Task.detached(priority: .userInitiated) {
                    try SegmentNormalizer.normalize(nativeSegments, sourceDurationMs: sourceDuration)
                }.value
                let completed = Date()
                let processingMs = max(0, Int((completed.timeIntervalSince(started) * 1_000).rounded()))
                let result = TranscriptionResult(
                    jobID: source.jobID, language: transcript.language,
                    engine: EngineIdentity(id: engine.identifier, version: engineVersion(engine.identifier)),
                    source: ResultSource(
                        file: source.bundleFilename, durationMs: sourceDuration,
                        bytes: source.byteCount, sha256: source.sha256
                    ),
                    segments: segments,
                    metrics: ProcessingMetrics(
                        startedAt: RFC3339.string(from: started), completedAt: RFC3339.string(from: completed),
                        processingMs: processingMs
                    )
                )
                try ContractValidation.validate(result)
                let run = makeRun(
                    runID: runID, source: source, request: request, engineID: engine.identifier,
                    status: .completed, started: started, completed: completed,
                    processingMs: processingMs, sourceDurationMs: sourceDuration, failure: nil,
                    runtime: transcript.runtime
                )
                let diagnostics = EngineOutputDocument(
                    runID: runID, jobID: source.jobID, engineID: engine.identifier,
                    results: transcript.diagnostics
                )
                let quality: TranscriptQualityDocument? = if request.mode.isWhisper {
                    await Task.detached(priority: .utility) {
                        TranscriptQualityAnalyzer.analyze(runID: runID, jobID: source.jobID, segments: result.segments)
                    }.value
                } else { nil }
                try Task.checkCancellation()
                completedBundle = try await runStore.write(
                    job: source.job, result: result, run: run, diagnostics: diagnostics,
                    quality: quality
                )
                finalizedAudioMs = sourceDuration
                status = "Transcription completed."
                await loadHistory()
                onRunChanged?()
            } catch is CancellationError {
                let completed = Date()
                let processingMs = max(0, Int((completed.timeIntervalSince(started) * 1_000).rounded()))
                let run = makeRun(
                    runID: runID, source: source, request: request, engineID: engine.identifier,
                    status: .cancelled, started: started, completed: completed,
                    processingMs: processingMs, sourceDurationMs: source.durationMs, failure: "cancelled"
                )
                try? await runStore.writeIncomplete(run)
                status = "Cancelled. The source remains available for another run."
                await loadHistory()
                onRunChanged?()
            } catch {
                let completed = Date()
                let processingMs = max(0, Int((completed.timeIntervalSince(started) * 1_000).rounded()))
                let run = makeRun(
                    runID: runID, source: source, request: request, engineID: engine.identifier,
                    status: .failed, started: started, completed: completed,
                    processingMs: processingMs, sourceDurationMs: source.durationMs,
                    failure: error.localizedDescription
                )
                let failureDocument = await whisperFailureDocument(
                    error: error, runID: runID, source: source, request: request,
                    resultPublish: whisperReachedResultPublish
                )
                try? await runStore.writeIncomplete(run, failure: failureDocument)
                show(error)
                await loadHistory()
                onRunChanged?()
            }
        }
    }

    func cancel() {
        guard isTranscribing else { return }
        status = "Cancelling…"
        transcriptionTask?.cancel()
        Task {
            await fastEngine.cancel()
            await academicEngine.cancel()
            await whisperEngine.cancel()
        }
    }

    func refreshWhisperModels() async {
        whisperModels = await whisperModelStore.statuses()
        whisperVADModel = await whisperModelStore.vadStatus()
    }

    func testWhisperModel(_ id: WhisperModelID = .smallEnglish) async {
        guard !isTestingWhisperModel, !isTranscribing else { return }
        isTestingWhisperModel = true
        whisperModelTestStatus = "Verifying model file and initializing whisper.cpp…"
        whisperModelTestLogs = []
        defer { isTestingWhisperModel = false }
        do {
            let report = try await whisperEngine.testModel(
                modelID: id, backend: whisperBackend,
                flashAttention: whisperFlashAttention
            )
            let active = report.metalActive.map { $0 ? "verified active" : "not active" } ?? "not independently verified"
            whisperModelTestStatus = "Model verified. Context and state initialized. Metal: \(active)."
            whisperModelTestLogs = report.logs
        } catch let failure as WhisperRuntimeFailure {
            whisperModelTestStatus = "Failed at \(failure.details.stage.rawValue): \(failure.localizedDescription)"
            whisperModelTestLogs = failure.details.logs
        } catch {
            whisperModelTestStatus = "Model test failed: \(error.localizedDescription)"
        }
    }

    func installWhisperModel(_ id: WhisperModelID, from url: URL) async {
        guard !isTranscribing, !isTestingWhisperModel else { show(WhisperEngineError.resourceBusy); return }
        do {
            try await whisperModelStore.install(model: id, from: url)
            await refreshWhisperModels()
        } catch { show(error) }
    }

    func removeWhisperModel(_ id: WhisperModelID) async {
        guard !isTranscribing, !isTestingWhisperModel else { show(WhisperEngineError.resourceBusy); return }
        do { try await whisperModelStore.remove(id); await refreshWhisperModels() }
        catch { show(error) }
    }

    func installWhisperVADModel(from url: URL) async {
        guard !isTranscribing, !isTestingWhisperModel else { show(WhisperEngineError.resourceBusy); return }
        do { try await whisperModelStore.installVADModel(from: url); await refreshWhisperModels() }
        catch { show(error) }
    }

    func removeWhisperVADModel() async {
        guard !isTranscribing, !isTestingWhisperModel else { show(WhisperEngineError.resourceBusy); return }
        do { try await whisperModelStore.removeVADModel(); await refreshWhisperModels() }
        catch { show(error) }
    }

    func selectHistory(_ item: RunHistoryItem) {
        guard let result = item.result else { return }
        completedBundle = CompletedBundle(url: item.url, result: result, run: item.run)
    }

    func loadHistory() async {
        guard let source = selectedSource else { history = []; return }
        let store = RunStore(
            jobsRoot: source.localURL.deletingLastPathComponent().deletingLastPathComponent()
        )
        history = (try? await store.history(jobID: source.jobID)) ?? []
    }

    private func requestSpeechAuthorization() async throws {
        let current = SFSpeechRecognizer.authorizationStatus()
        let authorization: SFSpeechRecognizerAuthorizationStatus
        if current == .notDetermined {
            authorization = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        } else { authorization = current }
        guard authorization == .authorized else {
            throw ULTRANSCContractError.invalid("Allow Speech Recognition in Settings to transcribe on device.")
        }
    }

    private func apply(_ progress: EngineProgress, mode: TranscriptionMode) {
        switch progress {
        case .preparingAssets:
            status = mode.isWhisper ? "Preparing the local Whisper model and audio…" : "Preparing the on-device Speech model…"
            assetDownloadFraction = nil
        case .downloadingAssets(let fraction):
            status = "Downloading the on-device Speech model…"; assetDownloadFraction = fraction
        case .transcribing(let finalized):
            status = switch mode {
            case .fast: "Transcribing with Apple Speech…"
            case .academic: "Transcribing with Apple Dictation…"
            case .whisperSmall, .whisperMedium: "Transcribing with whisper.cpp…"
            }
            assetDownloadFraction = nil; finalizedAudioMs = max(finalizedAudioMs, finalized)
        case .transcribingFraction(let fraction):
            status = "Transcribing with whisper.cpp…"
            assetDownloadFraction = SafeProgress.fraction(fraction).value
        case .finalizing:
            status = "Finalizing transcript…"
        }
    }

    private func beginElapsedUpdates(from start: Date) {
        elapsedTask?.cancel()
        elapsedTask = Task {
            while !Task.isCancelled {
                elapsedMs = max(0, Int(Date().timeIntervalSince(start) * 1_000))
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func makeRun(
        runID: String, source: ImportedSource, request: TranscriptionRequest, engineID: String,
        status: RunStatus, started: Date, completed: Date, processingMs: Int,
        sourceDurationMs: Int, failure: String?, runtime: EngineRuntimeDetails? = nil
    ) -> RunMetadata {
        RunMetadata(
            runID: runID, jobID: source.jobID, status: status,
            engine: EngineIdentity(id: engineID, version: engineVersion(engineID)),
            configuration: EngineConfigurationRecord(request: request),
            startedAt: RFC3339.string(from: started), completedAt: RFC3339.string(from: completed),
            processingMs: processingMs, sourceDurationMs: sourceDurationMs,
            realTimeFactor: RunMetadata.realTimeFactor(processingMs: processingMs, sourceDurationMs: sourceDurationMs),
            device: DeviceDetails.current, thermal: thermal.finish(), failure: failure, runtime: runtime
        )
    }

    private func show(_ error: Error) {
        errorMessage = error.localizedDescription
        status = "Unable to complete transcription."
    }

    private func engineVersion(_ engineID: String) -> String? {
        engineID == whisperEngine.identifier ? WhisperCppEngine.upstreamVersion : nil
    }

    private func whisperFailureDocument(
        error: Error, runID: String, source: ImportedSource,
        request: TranscriptionRequest, resultPublish: Bool
    ) async -> WhisperFailureDocument? {
        guard let options = request.whisper else { return nil }
        let details: WhisperFailureDetails
        if let failure = error as? WhisperRuntimeFailure {
            details = failure.details
        } else {
            let model = WhisperModel.specification(for: options.modelID)
            let preflight = try? await whisperModelStore.preflight(for: options.modelID)
            details = WhisperFailureDetails(
                stage: resultPublish ? .resultPublish : .modelPreflight,
                message: error.localizedDescription, returnCode: nil,
                modelPath: preflight?.url.lastPathComponent ?? "unavailable",
                modelExists: preflight?.exists ?? false,
                modelBytes: preflight?.actualBytes,
                expectedModelBytes: model.expectedBytes,
                modelHashStatus: preflight?.hashStatus ?? .notChecked,
                requestedBackend: options.backend.rawValue,
                metalRequested: options.backend.requestsGPU,
                coreMLRequested: options.backend.requestsCoreML,
                flashAttention: options.flashAttention,
                audioSampleCount: nil, audioSampleRate: nil, audioChannels: nil,
                audioSamplesFinite: nil, sourceDurationMs: source.durationMs,
                language: request.language, contextInitialized: false,
                stateInitialized: false, vadRequested: options.vadEnabled,
                vadModelPath: options.vadEnabled ? WhisperVADModel.sileroV620.filename : nil,
                vadModelHashStatus: nil, stages: [], logs: []
            )
        }
        return WhisperFailureDocument(
            runID: runID, jobID: source.jobID,
            modelID: options.modelID.rawValue, details: details
        )
    }
}
