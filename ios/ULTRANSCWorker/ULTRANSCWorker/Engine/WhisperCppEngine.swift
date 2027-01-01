import Foundation
import UIKit
import whisper

enum WhisperEngineError: LocalizedError {
    case missingConfiguration
    case coreMLUnavailable
    case memoryPressure
    case unsupportedLanguage(String)
    case resourceBusy

    var errorDescription: String? {
        switch self {
        case .missingConfiguration: "Whisper configuration is missing."
        case .coreMLUnavailable: "The Core ML encoder is not installed for this model. Use Metal or install a matching compiled encoder."
        case .memoryPressure: "The device reported memory pressure while running Whisper. Try Whisper Small."
        case .unsupportedLanguage(let language): "The installed Phase 4 Whisper models are English-only and cannot transcribe \(language)."
        case .resourceBusy: "Whisper models cannot be changed while a model test or transcription is active."
        }
    }
}

struct WhisperRuntimeFailure: LocalizedError, Sendable {
    let details: WhisperFailureDetails
    var errorDescription: String? { details.message }
}

struct WhisperModelTestReport: Equatable, Sendable {
    let modelID: WhisperModelID
    let backend: WhisperBackend
    let contextInitialized: Bool
    let stateInitialized: Bool
    let metalCompiled: Bool
    let metalActive: Bool?
    let logs: [WhisperLogEntry]
}

private final class WhisperCallbackState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var memoryPressure = false
    private var logEntries: [WhisperLogEntry] = []
    private var stageEvents: [WhisperStageEvent] = []
    private var currentStage: WhisperRuntimeStage = .modelPreflight
    private var preflight: WhisperModelPreflight?
    private var vadPreflight: WhisperVADModelPreflight?
    private var audio: WhisperAudio?
    private var contextInitialized = false
    private var stateInitialized = false
    private var returnCode: Int32?
    let model: WhisperModel
    let modelURL: URL
    let request: TranscriptionRequest
    let options: WhisperOptions
    let progress: @Sendable (EngineProgress) -> Void
    private var memoryObserver: NSObjectProtocol?

    init(
        model: WhisperModel, modelURL: URL, request: TranscriptionRequest,
        options: WhisperOptions, progress: @escaping @Sendable (EngineProgress) -> Void
    ) {
        self.model = model
        self.modelURL = modelURL
        self.request = request
        self.options = options
        self.progress = progress
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.markMemoryPressure() }
        mark(.modelPreflight)
    }

    deinit { if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) } }
    func cancel() { lock.withLock { cancelled = true } }
    func shouldAbort() -> Bool { lock.withLock { cancelled || memoryPressure } }
    func markMemoryPressure() { lock.withLock { memoryPressure = true; cancelled = true } }
    func mark(_ stage: WhisperRuntimeStage) {
        lock.withLock {
            currentStage = stage
            stageEvents.append(WhisperStageEvent(stage: stage, at: RFC3339.string(from: Date())))
        }
    }
    func setPreflight(_ value: WhisperModelPreflight) { lock.withLock { preflight = value } }
    func setVADPreflight(_ value: WhisperVADModelPreflight) { lock.withLock { vadPreflight = value } }
    func setAudio(_ value: WhisperAudio) { lock.withLock { audio = value } }
    func setContextInitialized() { lock.withLock { contextInitialized = true } }
    func setStateInitialized() { lock.withLock { stateInitialized = true } }
    func setReturnCode(_ value: Int32) { lock.withLock { returnCode = value } }
    func append(level: WhisperLogLevel, message: String) {
        let clean = message
            .replacingOccurrences(
                of: modelURL.deletingLastPathComponent().path,
                with: "<models>"
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        lock.withLock {
            logEntries.append(WhisperLogEntry(level: level, message: clean))
            if logEntries.count > 200 { logEntries.removeFirst(logEntries.count - 200) }
        }
    }
    func snapshot() -> (
        logs: [WhisperLogEntry], stages: [WhisperStageEvent], memoryPressure: Bool,
        preflight: WhisperModelPreflight?, vadPreflight: WhisperVADModelPreflight?,
        audio: WhisperAudio?, contextInitialized: Bool,
        stateInitialized: Bool, returnCode: Int32?, stage: WhisperRuntimeStage
    ) {
        lock.withLock {
            (logEntries, stageEvents, memoryPressure, preflight, vadPreflight, audio, contextInitialized, stateInitialized, returnCode, currentStage)
        }
    }
    func failure(
        _ message: String, stage explicitStage: WhisperRuntimeStage? = nil,
        returnCode explicitCode: Int32? = nil
    ) -> WhisperRuntimeFailure {
        let value = snapshot()
        return WhisperRuntimeFailure(details: WhisperFailureDetails(
            stage: explicitStage ?? value.stage, message: message,
            returnCode: explicitCode ?? value.returnCode, modelPath: modelURL.lastPathComponent,
            modelExists: value.preflight?.exists ?? FileManager.default.fileExists(atPath: modelURL.path),
            modelBytes: value.preflight?.actualBytes, expectedModelBytes: model.expectedBytes,
            modelHashStatus: value.preflight?.hashStatus ?? .notChecked,
            requestedBackend: options.backend.rawValue, metalRequested: options.backend.requestsGPU,
            coreMLRequested: options.backend.requestsCoreML, flashAttention: options.flashAttention,
            audioSampleCount: value.audio?.samples.count, audioSampleRate: value.audio?.sampleRate,
            audioChannels: value.audio?.channels,
            audioSamplesFinite: value.audio.map { $0.samples.allSatisfy(\.isFinite) },
            sourceDurationMs: request.sourceDurationMs ?? value.audio?.durationMs,
            language: request.language, contextInitialized: value.contextInitialized,
            stateInitialized: value.stateInitialized,
            vadRequested: options.vadEnabled,
            vadModelPath: value.vadPreflight?.url.lastPathComponent,
            vadModelHashStatus: value.vadPreflight?.hashStatus,
            stages: value.stages, logs: value.logs
        ))
    }
}

private let whisperProgressCallback: whisper_progress_callback = { _, _, value, userData in
    guard let userData else { return }
    let state = Unmanaged<WhisperCallbackState>.fromOpaque(userData).takeUnretainedValue()
    state.progress(.transcribingFraction(SafeProgress.fraction(Double(value) / 100).value))
}

private let whisperAbortCallback: ggml_abort_callback = { userData in
    guard let userData else { return true }
    return Unmanaged<WhisperCallbackState>.fromOpaque(userData).takeUnretainedValue().shouldAbort()
}

private let whisperLogCallback: ggml_log_callback = { level, text, userData in
    guard let userData, let text else { return }
    let mapped: WhisperLogLevel
    switch level {
    case GGML_LOG_LEVEL_DEBUG: mapped = .debug
    case GGML_LOG_LEVEL_INFO: mapped = .info
    case GGML_LOG_LEVEL_WARN: mapped = .warning
    case GGML_LOG_LEVEL_ERROR: mapped = .error
    case GGML_LOG_LEVEL_CONT: mapped = .continuation
    default: mapped = .unknown
    }
    Unmanaged<WhisperCallbackState>.fromOpaque(userData).takeUnretainedValue()
        .append(level: mapped, message: String(cString: text))
}

final class WhisperCppEngine: TranscriptionEngine, @unchecked Sendable {
    let identifier = "whisper.cpp"
    static let upstreamVersion = "v1.9.4"
    static let upstreamCommit = "927cfce34f31707e17f2bff35c349632fb9e2c3a"

    private let modelStore: WhisperModelStore
    private let lock = NSLock()
    private var activeState: WhisperCallbackState?

    init(modelStore: WhisperModelStore) { self.modelStore = modelStore }

    func transcribe(
        audioURL: URL,
        request: TranscriptionRequest,
        progress: @escaping @Sendable (EngineProgress) -> Void
    ) async throws -> EngineTranscript {
        guard let options = request.whisper else { throw WhisperEngineError.missingConfiguration }
        guard request.language.lowercased().hasPrefix("en") else {
            throw WhisperEngineError.unsupportedLanguage(request.language)
        }
        let model = WhisperModel.specification(for: options.modelID)
        let modelURL = await modelStore.modelLocation(for: options.modelID)
        let state = WhisperCallbackState(
            model: model, modelURL: modelURL, request: request,
            options: options, progress: progress
        )
        let claimed = lock.withLock {
            guard activeState == nil else { return false }
            activeState = state
            return true
        }
        guard claimed else { throw WhisperEngineError.resourceBusy }
        defer { lock.withLock { activeState = nil } }
        await modelStore.beginUsage(model: options.modelID, includesVAD: options.vadEnabled)

        do {
            progress(.preparingAssets)
            var preflight = try await modelStore.preflight(for: options.modelID)
            state.setPreflight(preflight)
            guard preflight.exists else {
                throw state.failure(
                    "\(model.displayName) is not installed. Import and verify it in Settings > Advanced > Diagnostics > Whisper Engine Lab.",
                    stage: .modelPreflight
                )
            }
            guard preflight.isRegularFile, preflight.actualBytes == model.expectedBytes else {
                throw state.failure("The installed Whisper model has an invalid file type or size.", stage: .modelPreflight)
            }
            state.mark(.modelFileOpen)
            let handle = try FileHandle(forReadingFrom: preflight.url)
            try handle.close()
            preflight = try await modelStore.verifyHash(preflight)
            state.setPreflight(preflight)
            guard preflight.hashStatus == .verified else {
                throw state.failure("The installed Whisper model failed SHA-256 verification.", stage: .modelHashVerified)
            }
            state.mark(.modelHashVerified)
            if options.backend.requestsCoreML, !(await modelStore.hasCoreMLEncoder(for: options.modelID)) {
                throw state.failure(WhisperEngineError.coreMLUnavailable.localizedDescription, stage: .modelPreflight)
            }

            var vadModelURL: URL?
            if options.vadEnabled {
                state.mark(.vadModelPreflight)
                var vadPreflight = try await modelStore.vadPreflight()
                state.setVADPreflight(vadPreflight)
                guard vadPreflight.exists else {
                    throw state.failure(
                        "VAD requested, but the verified Whisper VAD model is not installed.",
                        stage: .vadModelPreflight
                    )
                }
                guard vadPreflight.isRegularFile,
                      vadPreflight.actualBytes == vadPreflight.model.expectedBytes else {
                    throw state.failure("The installed Whisper VAD model has an invalid file type or size.", stage: .vadModelPreflight)
                }
                vadPreflight = try await modelStore.verifyVADHash(vadPreflight)
                state.setVADPreflight(vadPreflight)
                guard vadPreflight.hashStatus == .verified else {
                    throw state.failure("The installed Whisper VAD model failed SHA-256 verification.", stage: .vadModelHashVerified)
                }
                state.mark(.vadModelHashVerified)
                vadModelURL = vadPreflight.url
            }

            state.mark(.audioDecodeStart)
            let audio = try await WhisperAudioDecoder.decode(audioURL)
            state.setAudio(audio)
            try Self.validate(audio: audio, state: state)
            state.mark(.audioDecodeComplete)
            try Task.checkCancellation()
            let resolvedVADModelURL = vadModelURL

            let transcript = try await withTaskCancellationHandler {
                try await Task.detached(priority: .userInitiated) {
                    try Self.run(
                        model: model, modelURL: modelURL, vadModelURL: resolvedVADModelURL,
                        audio: audio, request: request, options: options, state: state
                    )
                }.value
            } onCancel: { state.cancel() }
            await modelStore.endUsage(model: options.modelID, includesVAD: options.vadEnabled)
            return transcript
        } catch is CancellationError {
            await modelStore.endUsage(model: options.modelID, includesVAD: options.vadEnabled)
            throw CancellationError()
        } catch let failure as WhisperRuntimeFailure {
            await modelStore.endUsage(model: options.modelID, includesVAD: options.vadEnabled)
            throw failure
        } catch {
            await modelStore.endUsage(model: options.modelID, includesVAD: options.vadEnabled)
            throw state.failure(error.localizedDescription)
        }
    }

    func testModel(
        modelID: WhisperModelID,
        backend: WhisperBackend,
        flashAttention: Bool
    ) async throws -> WhisperModelTestReport {
        let options = WhisperOptions(
            modelID: modelID, backend: backend,
            useVocabularyPrompt: false, flashAttention: flashAttention
        )
        let request = TranscriptionRequest(
            language: "en-US", mode: modelID == .smallEnglish ? .whisperSmall : .whisperMedium,
            academic: nil, vocabulary: [], whisper: options
        )
        let model = WhisperModel.specification(for: modelID)
        let modelURL = await modelStore.modelLocation(for: modelID)
        let state = WhisperCallbackState(
            model: model, modelURL: modelURL, request: request,
            options: options, progress: { _ in }
        )
        let claimed = lock.withLock {
            guard activeState == nil else { return false }
            activeState = state
            return true
        }
        guard claimed else { throw WhisperEngineError.resourceBusy }
        defer { lock.withLock { activeState = nil } }
        await modelStore.beginUsage(model: modelID, includesVAD: false)
        do {
        var preflight = try await modelStore.preflight(for: modelID)
        state.setPreflight(preflight)
        guard preflight.exists, preflight.isRegularFile,
              preflight.actualBytes == model.expectedBytes else {
            throw state.failure(
                preflight.exists ? "The installed model failed size or SHA-256 verification." : "\(model.displayName) is not installed.",
                stage: .modelPreflight
            )
        }
        state.mark(.modelFileOpen)
        let handle = try FileHandle(forReadingFrom: preflight.url)
        try handle.close()
        preflight = try await modelStore.verifyHash(preflight)
        state.setPreflight(preflight)
        guard preflight.hashStatus == .verified else {
            throw state.failure("The installed model failed SHA-256 verification.", stage: .modelHashVerified)
        }
        state.mark(.modelHashVerified)
        let report = try await Task.detached(priority: .userInitiated) {
            try Self.initializeOnly(modelURL: modelURL, options: options, state: state)
        }.value
        await modelStore.endUsage(model: modelID, includesVAD: false)
        return report
        } catch {
            await modelStore.endUsage(model: modelID, includesVAD: false)
            throw error
        }
    }

    func cancel() async { lock.withLock { activeState?.cancel() } }

    private static func validate(audio: WhisperAudio, state: WhisperCallbackState) throws {
        if let message = WhisperAudioContract.validationError(
            samples: audio.samples, sampleRate: audio.sampleRate, channels: audio.channels
        ) {
            throw state.failure(message, stage: .audioDecodeComplete)
        }
    }

    private static func contextParameters(options: WhisperOptions) -> whisper_context_params {
        var parameters = whisper_context_default_params()
        #if targetEnvironment(simulator)
        parameters.use_gpu = false
        parameters.flash_attn = false
        #else
        parameters.use_gpu = options.backend.requestsGPU
        parameters.flash_attn = options.backend.requestsGPU && options.flashAttention
        #endif
        return parameters
    }

    private static func initializeOnly(
        modelURL: URL, options: WhisperOptions, state: WhisperCallbackState
    ) throws -> WhisperModelTestReport {
        let opaque = Unmanaged.passUnretained(state).toOpaque()
        whisper_log_set(whisperLogCallback, opaque)
        defer { whisper_log_set(nil, nil) }
        state.mark(.whisperContextParams)
        let parameters = contextParameters(options: options)
        state.mark(.whisperContextInit)
        guard let context = modelURL.path.withCString({
            whisper_init_from_file_with_params_no_state($0, parameters)
        }) else {
            throw state.failure("whisper_init_from_file_with_params_no_state returned null.", stage: .whisperContextInit)
        }
        state.setContextInitialized()
        defer { whisper_free(context) }
        state.mark(.whisperStateInit)
        guard let whisperState = whisper_init_state(context) else {
            throw state.failure("whisper_init_state returned null.", stage: .whisperStateInit)
        }
        state.setStateInitialized()
        defer { whisper_free_state(whisperState) }
        state.mark(.backendDetection)
        let snapshot = state.snapshot()
        let messages = snapshot.logs.map(\.message)
        let systemInfo = whisper_print_system_info().map { String(cString: $0) }
        return WhisperModelTestReport(
            modelID: options.modelID, backend: options.backend,
            contextInitialized: true, stateInitialized: true,
            metalCompiled: WhisperRuntimeLog.metalCompiled(systemInfo: systemInfo),
            metalActive: WhisperRuntimeLog.metalActive(in: messages), logs: snapshot.logs
        )
    }

    private static func run(
        model: WhisperModel, modelURL: URL, vadModelURL: URL?, audio: WhisperAudio,
        request: TranscriptionRequest, options: WhisperOptions, state: WhisperCallbackState
    ) throws -> EngineTranscript {
        let opaque = Unmanaged.passUnretained(state).toOpaque()
        whisper_log_set(whisperLogCallback, opaque)
        defer { whisper_log_set(nil, nil) }

        state.mark(.whisperContextParams)
        let contextParameters = contextParameters(options: options)
        state.mark(.whisperContextInit)
        guard let context = modelURL.path.withCString({ pointer in
            options.vadEnabled
                ? whisper_init_from_file_with_params(pointer, contextParameters)
                : whisper_init_from_file_with_params_no_state(pointer, contextParameters)
        }) else {
            throw state.failure("whisper context initialization returned null.", stage: .whisperContextInit)
        }
        state.setContextInitialized()
        defer { whisper_free(context) }
        state.mark(.whisperStateInit)
        let whisperState: OpaquePointer?
        if options.vadEnabled {
            // whisper_full owns/uses the context's default state and is the only v1.9.4
            // full-transcription entry point that performs its integrated VAD pass.
            whisperState = nil
        } else {
            guard let initialized = whisper_init_state(context) else {
                throw state.failure("whisper_init_state returned null.", stage: .whisperStateInit)
            }
            whisperState = initialized
        }
        state.setStateInitialized()
        defer { if let whisperState { whisper_free_state(whisperState) } }
        state.mark(.backendDetection)

        var parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        parameters.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.processorCount - 2)))
        parameters.translate = false
        parameters.no_context = options.noContext
        if let maximum = options.maxTextContext {
            parameters.n_max_text_ctx = Int32(clamping: maximum)
        }
        parameters.no_timestamps = false
        parameters.single_segment = false
        parameters.print_special = false
        parameters.print_progress = false
        parameters.print_realtime = false
        parameters.print_timestamps = false
        parameters.progress_callback = whisperProgressCallback
        parameters.progress_callback_user_data = opaque
        parameters.abort_callback = whisperAbortCallback
        parameters.abort_callback_user_data = opaque
        parameters.vad = options.vadEnabled
        parameters.vad_params = whisper_vad_default_params()

        let language = request.language.split(separator: "-").first.map(String.init) ?? request.language
        let prompt = options.useVocabularyPrompt && !request.vocabulary.isEmpty
            ? request.vocabulary.joined(separator: ", ") : nil
        state.mark(.whisperFullStart)
        state.mark(.whisperFullRunning)
        let infer: (UnsafePointer<CChar>?) -> Int32 = { vadPathPointer in
            parameters.vad_model_path = vadPathPointer
            return language.withCString { languagePointer in
                parameters.language = languagePointer
                if let prompt {
                    return prompt.withCString { promptPointer in
                        parameters.initial_prompt = promptPointer
                        return audio.samples.withUnsafeBufferPointer {
                            if options.vadEnabled {
                                return whisper_full(context, parameters, $0.baseAddress, Int32($0.count))
                            }
                            return whisper_full_with_state(context, whisperState!, parameters, $0.baseAddress, Int32($0.count))
                        }
                    }
                }
                return audio.samples.withUnsafeBufferPointer {
                    if options.vadEnabled {
                        return whisper_full(context, parameters, $0.baseAddress, Int32($0.count))
                    }
                    return whisper_full_with_state(context, whisperState!, parameters, $0.baseAddress, Int32($0.count))
                }
            }
        }
        let resultCode: Int32
        if let vadModelURL {
            resultCode = vadModelURL.path.withCString { infer($0) }
        } else {
            resultCode = infer(nil)
        }
        state.setReturnCode(resultCode)

        let snapshot = state.snapshot()
        if snapshot.memoryPressure { throw state.failure(WhisperEngineError.memoryPressure.localizedDescription) }
        if state.shouldAbort() || Task.isCancelled { throw CancellationError() }
        guard resultCode == 0 else {
            throw state.failure(
                "\(options.vadEnabled ? "whisper_full" : "whisper_full_with_state") failed with code \(resultCode).",
                stage: .whisperFullRunning, returnCode: resultCode
            )
        }
        state.mark(.whisperFullComplete)

        state.mark(.segmentExtraction)
        let segmentCount = options.vadEnabled
            ? Int(whisper_full_n_segments(context))
            : Int(whisper_full_n_segments_from_state(whisperState!))
        let native = (0..<segmentCount).map { index -> WhisperNativeSegment in
            if options.vadEnabled {
                return WhisperNativeSegment(
                    startCentiseconds: whisper_full_get_segment_t0(context, Int32(index)),
                    endCentiseconds: whisper_full_get_segment_t1(context, Int32(index)),
                    text: String(cString: whisper_full_get_segment_text(context, Int32(index)))
                )
            }
            return WhisperNativeSegment(
                startCentiseconds: whisper_full_get_segment_t0_from_state(whisperState!, Int32(index)),
                endCentiseconds: whisper_full_get_segment_t1_from_state(whisperState!, Int32(index)),
                text: String(cString: whisper_full_get_segment_text_from_state(whisperState!, Int32(index)))
            )
        }
        state.mark(.canonicalMapping)
        let timed = WhisperSegmentAdapter.timedText(native)
        let diagnostics = timed.map {
            EngineOutputResult(
                startMs: Int(($0.startSeconds * 1_000).rounded()),
                endMs: Int(($0.endSeconds * 1_000).rounded()),
                chosenText: $0.text, alternatives: []
            )
        }
        let finalSnapshot = state.snapshot()
        let messages = finalSnapshot.logs.map(\.message)
        let systemInfo = whisper_print_system_info().map { String(cString: $0) }
        #if DEBUG
        let buildConfiguration = "debug"
        #else
        let buildConfiguration = "release"
        #endif
        let runtime = EngineRuntimeDetails(
            modelID: model.id.rawValue, modelBytes: model.expectedBytes, modelSHA256: model.sha256,
            quantization: model.quantization, requestedBackend: options.backend.rawValue,
            metalCompiled: WhisperRuntimeLog.metalCompiled(systemInfo: systemInfo),
            metalActive: WhisperRuntimeLog.metalActive(in: messages),
            coreMLRequested: options.backend.requestsCoreML,
            coreMLLoaded: WhisperRuntimeLog.coreMLLoaded(in: messages),
            buildConfiguration: buildConfiguration,
            systemInfo: systemInfo,
            useGPU: options.backend.requestsGPU,
            flashAttention: options.flashAttention,
            noContext: options.noContext,
            vadEnabled: options.vadEnabled,
            vadActive: options.vadEnabled ? true : nil,
            vadSpeechSegmentCount: options.vadEnabled ? Int(whisper_full_n_vad_segments(context)) : nil,
            vadModelID: options.vadEnabled ? WhisperVADModel.sileroV620.id : nil,
            vadModelSHA256: options.vadEnabled ? WhisperVADModel.sileroV620.sha256 : nil,
            vadModelVerified: options.vadEnabled ? true : nil,
            vadParameters: options.vadEnabled ? WhisperVADParametersRecord(
                threshold: parameters.vad_params.threshold,
                minSpeechDurationMs: parameters.vad_params.min_speech_duration_ms,
                minSilenceDurationMs: parameters.vad_params.min_silence_duration_ms,
                maxSpeechDurationSeconds: parameters.vad_params.max_speech_duration_s == Float.greatestFiniteMagnitude
                    ? nil : parameters.vad_params.max_speech_duration_s,
                speechPadMs: parameters.vad_params.speech_pad_ms,
                samplesOverlap: parameters.vad_params.samples_overlap
            ) : nil,
            nMaxTextContext: Int(parameters.n_max_text_ctx),
            language: language,
            initialPromptPresent: prompt != nil,
            initialPromptTermCount: options.useVocabularyPrompt ? request.vocabulary.count : 0
        )
        return EngineTranscript(language: request.language, segments: timed, diagnostics: diagnostics, runtime: runtime)
    }
}
