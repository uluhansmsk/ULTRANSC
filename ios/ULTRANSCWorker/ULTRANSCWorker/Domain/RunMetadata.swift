import Foundation

enum RunStatus: String, Codable, Sendable { case completed, failed, cancelled }

enum ThermalLevel: String, Codable, CaseIterable, Sendable, Comparable {
    case nominal, fair, serious, critical
    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

struct ThermalTransition: Codable, Equatable, Sendable {
    let at: String
    let state: ThermalLevel
}

struct ThermalRecord: Codable, Equatable, Sendable {
    let start: ThermalLevel
    let peak: ThermalLevel
    let end: ThermalLevel
    let transitions: [ThermalTransition]
}

struct RunDevice: Codable, Equatable, Sendable {
    let model: String
    let os: String
    let lowPowerMode: Bool

    enum CodingKeys: String, CodingKey {
        case model, os
        case lowPowerMode = "low_power_mode"
    }
}

struct EngineRuntimeDetails: Codable, Equatable, Sendable {
    let modelID: String
    let modelBytes: Int64
    let modelSHA256: String
    let quantization: String
    let requestedBackend: String
    let metalCompiled: Bool
    let metalActive: Bool?
    let coreMLRequested: Bool
    let coreMLLoaded: Bool
    let buildConfiguration: String
    let systemInfo: String?
    let useGPU: Bool?
    let flashAttention: Bool?
    let noContext: Bool?
    let vadEnabled: Bool?
    let vadActive: Bool?
    let vadSpeechSegmentCount: Int?
    let vadModelID: String?
    let vadModelSHA256: String?
    let vadModelVerified: Bool?
    let vadParameters: WhisperVADParametersRecord?
    let nMaxTextContext: Int?
    let language: String?
    let initialPromptPresent: Bool?
    let initialPromptTermCount: Int?

    enum CodingKeys: String, CodingKey {
        case quantization
        case modelID = "model_id"
        case modelBytes = "model_bytes"
        case modelSHA256 = "model_sha256"
        case requestedBackend = "requested_backend"
        case metalCompiled = "metal_compiled"
        case metalActive = "metal_active"
        case coreMLRequested = "coreml_requested"
        case coreMLLoaded = "coreml_loaded"
        case buildConfiguration = "build_configuration"
        case systemInfo = "system_info"
        case useGPU = "use_gpu"
        case flashAttention = "flash_attention"
        case noContext = "no_context"
        case vadEnabled = "vad_enabled"
        case vadActive = "vad_active"
        case vadSpeechSegmentCount = "vad_speech_segment_count"
        case vadModelID = "vad_model_id"
        case vadModelSHA256 = "vad_model_sha256"
        case vadModelVerified = "vad_model_verified"
        case vadParameters = "vad_parameters"
        case nMaxTextContext = "n_max_text_ctx"
        case language
        case initialPromptPresent = "initial_prompt_present"
        case initialPromptTermCount = "initial_prompt_term_count"
    }

    init(
        modelID: String, modelBytes: Int64, modelSHA256: String, quantization: String,
        requestedBackend: String, metalCompiled: Bool, metalActive: Bool?,
        coreMLRequested: Bool, coreMLLoaded: Bool, buildConfiguration: String,
        systemInfo: String?, useGPU: Bool? = nil, flashAttention: Bool? = nil,
        noContext: Bool? = nil, vadEnabled: Bool? = nil, vadActive: Bool? = nil,
        vadSpeechSegmentCount: Int? = nil, vadModelID: String? = nil,
        vadModelSHA256: String? = nil, vadModelVerified: Bool? = nil,
        vadParameters: WhisperVADParametersRecord? = nil, nMaxTextContext: Int? = nil,
        language: String? = nil, initialPromptPresent: Bool? = nil,
        initialPromptTermCount: Int? = nil
    ) {
        self.modelID = modelID; self.modelBytes = modelBytes; self.modelSHA256 = modelSHA256
        self.quantization = quantization; self.requestedBackend = requestedBackend
        self.metalCompiled = metalCompiled; self.metalActive = metalActive
        self.coreMLRequested = coreMLRequested; self.coreMLLoaded = coreMLLoaded
        self.buildConfiguration = buildConfiguration; self.systemInfo = systemInfo
        self.useGPU = useGPU; self.flashAttention = flashAttention; self.noContext = noContext
        self.vadEnabled = vadEnabled; self.vadActive = vadActive
        self.vadSpeechSegmentCount = vadSpeechSegmentCount; self.vadModelID = vadModelID
        self.vadModelSHA256 = vadModelSHA256; self.vadModelVerified = vadModelVerified
        self.vadParameters = vadParameters; self.nMaxTextContext = nMaxTextContext
        self.language = language; self.initialPromptPresent = initialPromptPresent
        self.initialPromptTermCount = initialPromptTermCount
    }
}

enum WhisperRuntimeStage: String, Codable, CaseIterable, Sendable {
    case modelPreflight = "model_preflight"
    case modelFileOpen = "model_file_open"
    case modelHashVerified = "model_hash_verified"
    case vadModelPreflight = "vad_model_preflight"
    case vadModelHashVerified = "vad_model_hash_verified"
    case audioDecodeStart = "audio_decode_start"
    case audioDecodeComplete = "audio_decode_complete"
    case whisperContextParams = "whisper_context_params"
    case whisperContextInit = "whisper_context_init"
    case whisperStateInit = "whisper_state_init"
    case backendDetection = "backend_detection"
    case whisperFullStart = "whisper_full_start"
    case whisperFullRunning = "whisper_full_running"
    case whisperFullComplete = "whisper_full_complete"
    case segmentExtraction = "segment_extraction"
    case canonicalMapping = "canonical_mapping"
    case resultPublish = "result_publish"
}

enum WhisperHashStatus: String, Codable, Sendable {
    case notChecked = "not_checked"
    case verified
    case mismatch
}

enum WhisperLogLevel: String, Codable, Sendable { case debug, info, warning, error, continuation, unknown }

struct WhisperLogEntry: Codable, Equatable, Sendable {
    let level: WhisperLogLevel
    let message: String
}

struct WhisperStageEvent: Codable, Equatable, Sendable {
    let stage: WhisperRuntimeStage
    let at: String
}

struct WhisperFailureDetails: Codable, Equatable, Sendable {
    let stage: WhisperRuntimeStage
    let message: String
    let returnCode: Int32?
    let modelPath: String
    let modelExists: Bool
    let modelBytes: Int64?
    let expectedModelBytes: Int64
    let modelHashStatus: WhisperHashStatus
    let requestedBackend: String
    let metalRequested: Bool
    let coreMLRequested: Bool
    let flashAttention: Bool
    let audioSampleCount: Int?
    let audioSampleRate: Double?
    let audioChannels: Int?
    let audioSamplesFinite: Bool?
    let sourceDurationMs: Int?
    let language: String
    let contextInitialized: Bool
    let stateInitialized: Bool
    let vadRequested: Bool?
    let vadModelPath: String?
    let vadModelHashStatus: WhisperHashStatus?
    let stages: [WhisperStageEvent]
    let logs: [WhisperLogEntry]

    enum CodingKeys: String, CodingKey {
        case stage, message, language, logs, stages
        case returnCode = "return_code"
        case modelPath = "model_path"
        case modelExists = "model_exists"
        case modelBytes = "model_bytes"
        case expectedModelBytes = "expected_model_bytes"
        case modelHashStatus = "model_hash_status"
        case requestedBackend = "requested_backend"
        case metalRequested = "metal_requested"
        case coreMLRequested = "coreml_requested"
        case flashAttention = "flash_attention"
        case audioSampleCount = "audio_sample_count"
        case audioSampleRate = "audio_sample_rate"
        case audioChannels = "audio_channels"
        case audioSamplesFinite = "audio_samples_finite"
        case sourceDurationMs = "source_duration_ms"
        case contextInitialized = "context_initialized"
        case stateInitialized = "state_initialized"
        case vadRequested = "vad_requested"
        case vadModelPath = "vad_model_path"
        case vadModelHashStatus = "vad_model_hash_status"
    }

    init(
        stage: WhisperRuntimeStage, message: String, returnCode: Int32?, modelPath: String,
        modelExists: Bool, modelBytes: Int64?, expectedModelBytes: Int64,
        modelHashStatus: WhisperHashStatus, requestedBackend: String,
        metalRequested: Bool, coreMLRequested: Bool, flashAttention: Bool,
        audioSampleCount: Int?, audioSampleRate: Double?, audioChannels: Int?,
        audioSamplesFinite: Bool?, sourceDurationMs: Int?, language: String,
        contextInitialized: Bool, stateInitialized: Bool,
        vadRequested: Bool? = nil, vadModelPath: String? = nil,
        vadModelHashStatus: WhisperHashStatus? = nil,
        stages: [WhisperStageEvent], logs: [WhisperLogEntry]
    ) {
        self.stage = stage; self.message = message; self.returnCode = returnCode
        self.modelPath = modelPath; self.modelExists = modelExists; self.modelBytes = modelBytes
        self.expectedModelBytes = expectedModelBytes; self.modelHashStatus = modelHashStatus
        self.requestedBackend = requestedBackend; self.metalRequested = metalRequested
        self.coreMLRequested = coreMLRequested; self.flashAttention = flashAttention
        self.audioSampleCount = audioSampleCount; self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels; self.audioSamplesFinite = audioSamplesFinite
        self.sourceDurationMs = sourceDurationMs; self.language = language
        self.contextInitialized = contextInitialized; self.stateInitialized = stateInitialized
        self.vadRequested = vadRequested; self.vadModelPath = vadModelPath
        self.vadModelHashStatus = vadModelHashStatus; self.stages = stages; self.logs = logs
    }
}

struct WhisperFailureDocument: Codable, Equatable, Sendable {
    let schema = "ultransc.whisper-failure"
    let version = 1
    let runID: String
    let jobID: String
    let engineID = "whisper.cpp"
    let modelID: String
    let details: WhisperFailureDetails

    enum CodingKeys: String, CodingKey {
        case schema, version, details
        case runID = "run_id"
        case jobID = "job_id"
        case engineID = "engine_id"
        case modelID = "model_id"
    }
}

struct RunMetadata: Codable, Equatable, Sendable {
    let schema = "ultransc.run"
    let version = 1
    let runID: String
    let jobID: String
    let status: RunStatus
    let engine: EngineIdentity
    let configuration: EngineConfigurationRecord
    let startedAt: String
    let completedAt: String
    let processingMs: Int
    let sourceDurationMs: Int
    let realTimeFactor: Double
    let device: RunDevice
    let thermal: ThermalRecord
    let failure: String?
    let runtime: EngineRuntimeDetails?

    enum CodingKeys: String, CodingKey {
        case schema, version, status, engine, configuration, device, thermal, failure, runtime
        case runID = "run_id"
        case jobID = "job_id"
        case startedAt = "started_at"
        case completedAt = "completed_at"
        case processingMs = "processing_ms"
        case sourceDurationMs = "source_duration_ms"
        case realTimeFactor = "real_time_factor"
    }

    static func realTimeFactor(processingMs: Int, sourceDurationMs: Int) -> Double {
        sourceDurationMs > 0 ? Double(processingMs) / Double(sourceDurationMs) : 0
    }

    init(
        runID: String, jobID: String, status: RunStatus, engine: EngineIdentity,
        configuration: EngineConfigurationRecord, startedAt: String, completedAt: String,
        processingMs: Int, sourceDurationMs: Int, realTimeFactor: Double,
        device: RunDevice, thermal: ThermalRecord, failure: String?,
        runtime: EngineRuntimeDetails? = nil
    ) {
        self.runID = runID; self.jobID = jobID; self.status = status; self.engine = engine
        self.configuration = configuration; self.startedAt = startedAt; self.completedAt = completedAt
        self.processingMs = processingMs; self.sourceDurationMs = sourceDurationMs
        self.realTimeFactor = realTimeFactor; self.device = device; self.thermal = thermal
        self.failure = failure; self.runtime = runtime
    }
}

struct EngineOutputDocument: Codable, Equatable, Sendable {
    let schema = "ultransc.engine-output"
    let version = 1
    let runID: String
    let jobID: String
    let engineID: String
    let results: [EngineOutputResult]

    enum CodingKeys: String, CodingKey {
        case schema, version, results
        case runID = "run_id"
        case jobID = "job_id"
        case engineID = "engine_id"
    }
}

struct EngineOutputResult: Codable, Equatable, Sendable {
    let startMs: Int
    let endMs: Int
    let chosenText: String
    let alternatives: [String]

    enum CodingKeys: String, CodingKey {
        case alternatives
        case startMs = "start_ms"
        case endMs = "end_ms"
        case chosenText = "chosen_text"
    }
}
