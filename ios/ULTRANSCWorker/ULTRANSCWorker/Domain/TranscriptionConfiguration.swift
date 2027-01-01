import Foundation

enum TranscriptionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fast
    case academic
    case whisperSmall = "whisper-small"
    case whisperMedium = "whisper-medium"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .fast: "Fast"
        case .academic: "Academic"
        case .whisperSmall: "Whisper Small"
        case .whisperMedium: "Whisper Medium"
        }
    }
    var engineID: String {
        switch self {
        case .fast: "apple-speech"
        case .academic: "apple-dictation"
        case .whisperSmall, .whisperMedium: "whisper.cpp"
        }
    }
    var isWhisper: Bool { self == .whisperSmall || self == .whisperMedium }
}

/// Stable product choices. These are intentionally separate from raw engine
/// modes so an Engine Lab experiment cannot redefine a user-facing preset.
enum TranscriptionPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case fast
    case accurate
    case academic

    var id: String { rawValue }
    var title: String {
        switch self {
        case .fast: "Fast"
        case .accurate: "Accurate"
        case .academic: "Academic"
        }
    }
    var subtitle: String {
        switch self {
        case .fast: "Apple Speech · Recommended"
        case .accurate: "Whisper Small · Best for technical lectures"
        case .academic: "Apple Dictation · Experimental"
        }
    }
    var mode: TranscriptionMode {
        switch self {
        case .fast: .fast
        case .accurate: .whisperSmall
        case .academic: .academic
        }
    }

    /// Accurate ships an English-only Whisper model.
    func supports(language: String) -> Bool {
        self != .accurate || language.lowercased().hasPrefix("en")
    }

    init(mode: TranscriptionMode) {
        switch mode {
        case .fast: self = .fast
        case .whisperSmall, .whisperMedium: self = .accurate
        case .academic: self = .academic
        }
    }

    static func inferred(from configuration: EngineConfigurationRecord) -> TranscriptionPreset? {
        if let raw = configuration.presetID, let preset = Self(rawValue: raw) { return preset }
        guard let mode = TranscriptionMode(rawValue: configuration.mode) else { return nil }
        switch mode {
        case .fast: return .fast
        case .academic: return .academic
        case .whisperSmall:
            return configuration.whisperModelID == WhisperModelID.smallEnglish.rawValue &&
                configuration.whisperBackend == WhisperBackend.metal.rawValue &&
                configuration.whisperVocabularyPrompt == false &&
                configuration.whisperFlashAttention == true &&
                configuration.whisperCarryPreviousContext == false &&
                configuration.whisperVAD == true &&
                configuration.whisperMaxTextContext == nil ? .accurate : nil
        case .whisperMedium: return nil
        }
    }
}

enum TranscriptionPresetAvailability: Equatable, Sendable {
    case available
    case needsWhisperModel
    case needsVADModel

    var isAvailable: Bool { self == .available }
}

enum WhisperBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case metal
    case metalCoreML = "metal-coreml"
    case cpuDiagnostic = "cpu-diagnostic"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .metal: "Metal"
        case .metalCoreML: "Metal + Core ML Encoder"
        case .cpuDiagnostic: "CPU Diagnostic"
        }
    }
    var requestsGPU: Bool { self != .cpuDiagnostic }
    var requestsCoreML: Bool { self == .metalCoreML }

    /// Core ML remains decodable for historical run metadata, but the
    /// production framework is deliberately Metal-only after the 4.4.1
    /// physical-regression incident. Do not offer an unavailable backend.
    static let availableExperimentalCases: [WhisperBackend] = [.metal, .cpuDiagnostic]
}

enum WhisperModelID: String, Codable, CaseIterable, Identifiable, Sendable {
    case smallEnglish = "small.en"
    case mediumEnglish = "medium.en"
    var id: String { rawValue }
}

struct WhisperOptions: Equatable, Sendable {
    let modelID: WhisperModelID
    let backend: WhisperBackend
    let useVocabularyPrompt: Bool
    let flashAttention: Bool
    let carryPreviousContext: Bool
    let vadEnabled: Bool
    let maxTextContext: Int?

    init(
        modelID: WhisperModelID,
        backend: WhisperBackend,
        useVocabularyPrompt: Bool,
        flashAttention: Bool = true,
        carryPreviousContext: Bool = true,
        vadEnabled: Bool = false,
        maxTextContext: Int? = nil
    ) {
        self.modelID = modelID
        self.backend = backend
        self.useVocabularyPrompt = useVocabularyPrompt
        self.flashAttention = backend.requestsGPU && flashAttention
        self.carryPreviousContext = carryPreviousContext
        self.vadEnabled = vadEnabled
        self.maxTextContext = maxTextContext.flatMap { $0 > 0 ? $0 : nil }
    }

    var experimentID: String {
        switch (carryPreviousContext, vadEnabled) {
        case (true, false): "W0"
        case (false, false): "W1"
        case (true, true): "W2"
        case (false, true): "W3"
        }
    }

    var noContext: Bool { !carryPreviousContext }

    /// Physically validated W3 configuration. Product Accurate runs must use
    /// this value rather than mutable Engine Lab controls.
    static let accurate = WhisperOptions(
        modelID: .smallEnglish,
        backend: .metal,
        useVocabularyPrompt: false,
        flashAttention: true,
        carryPreviousContext: false,
        vadEnabled: true,
        maxTextContext: nil
    )
}

struct AcademicOptions: Codable, Equatable, Sendable {
    var farField = true
    var atypicalSpeech = true
    var vocabularyProfileID = VocabularyProfile.general.id
    var customLanguageModelID: String?

    enum CodingKeys: String, CodingKey {
        case farField = "far_field"
        case atypicalSpeech = "atypical_speech"
        case vocabularyProfileID = "vocabulary_profile_id"
        case customLanguageModelID = "custom_language_model_id"
    }
}

struct TranscriptionRequest: Equatable, Sendable {
    let presetID: String?
    let language: String
    let mode: TranscriptionMode
    let academic: AcademicOptions?
    let vocabulary: [String]
    let whisper: WhisperOptions?
    let sourceDurationMs: Int?

    init(
        language: String,
        mode: TranscriptionMode,
        academic: AcademicOptions?,
        vocabulary: [String],
        whisper: WhisperOptions? = nil,
        sourceDurationMs: Int? = nil,
        presetID: String? = nil
    ) {
        self.presetID = presetID
        self.language = language
        self.mode = mode
        self.academic = academic
        self.vocabulary = vocabulary
        self.whisper = whisper
        self.sourceDurationMs = sourceDurationMs
    }
}

struct EngineConfigurationRecord: Codable, Equatable, Sendable {
    let presetID: String?
    let mode: String
    let farField: Bool?
    let atypicalSpeech: Bool?
    let vocabularyProfileID: String?
    let vocabularyCount: Int
    let customLanguageModelID: String?
    let whisperModelID: String?
    let whisperBackend: String?
    let whisperVocabularyPrompt: Bool?
    let whisperFlashAttention: Bool?
    let whisperCarryPreviousContext: Bool?
    let whisperVAD: Bool?
    let whisperVADModelID: String?
    let whisperMaxTextContext: Int?
    let whisperExperimentID: String?
    let whisperInitialPromptPresent: Bool?

    enum CodingKeys: String, CodingKey {
        case mode
        case presetID = "preset_id"
        case farField = "far_field"
        case atypicalSpeech = "atypical_speech"
        case vocabularyProfileID = "vocabulary_profile_id"
        case vocabularyCount = "vocabulary_count"
        case customLanguageModelID = "custom_language_model_id"
        case whisperModelID = "whisper_model_id"
        case whisperBackend = "whisper_backend"
        case whisperVocabularyPrompt = "whisper_vocabulary_prompt"
        case whisperFlashAttention = "whisper_flash_attention"
        case whisperCarryPreviousContext = "whisper_carry_previous_context"
        case whisperVAD = "whisper_vad"
        case whisperVADModelID = "whisper_vad_model_id"
        case whisperMaxTextContext = "whisper_max_text_context"
        case whisperExperimentID = "whisper_experiment_id"
        case whisperInitialPromptPresent = "whisper_initial_prompt_present"
    }

    init(request: TranscriptionRequest) {
        presetID = request.presetID
        mode = request.mode.rawValue
        farField = request.academic?.farField
        atypicalSpeech = request.academic?.atypicalSpeech
        vocabularyProfileID = request.academic?.vocabularyProfileID
        vocabularyCount = request.vocabulary.count
        customLanguageModelID = request.academic?.customLanguageModelID
        whisperModelID = request.whisper?.modelID.rawValue
        whisperBackend = request.whisper?.backend.rawValue
        whisperVocabularyPrompt = request.whisper?.useVocabularyPrompt
        whisperFlashAttention = request.whisper?.flashAttention
        whisperCarryPreviousContext = request.whisper?.carryPreviousContext
        whisperVAD = request.whisper?.vadEnabled
        whisperVADModelID = request.whisper?.vadEnabled == true ? WhisperVADModel.sileroV620.id : nil
        whisperMaxTextContext = request.whisper?.maxTextContext
        whisperExperimentID = request.whisper?.experimentID
        whisperInitialPromptPresent = request.whisper.map { $0.useVocabularyPrompt && !request.vocabulary.isEmpty }
    }
}
