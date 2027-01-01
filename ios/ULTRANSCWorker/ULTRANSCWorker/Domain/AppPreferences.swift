import Foundation

enum AutomaticTranscriptionChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case useDefault = "use-default"
    case ask
    var id: String { rawValue }
    var title: String {
        switch self { case .useDefault: "Use Default Mode"; case .ask: "Ask Every Time" }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = raw == Self.ask.rawValue ? .ask : .useDefault
    }
}

struct AppPreferences: Codable, Equatable, Sendable {
    var defaultLanguage = "en-US"
    var defaultMode = TranscriptionMode.fast
    var autoTranscribeRecordings = false
    var automaticTranscriptionChoice = AutomaticTranscriptionChoice.useDefault
    var lastExplicitMode: TranscriptionMode?
    var defaultVocabularyProfileID = VocabularyProfile.general.id
    var defaultContextID = "general"
    var recordingQuality = "lecture"
    var showTimestamps = true
    var keepScreenAwakeWhileTranscribing = true

    enum CodingKeys: String, CodingKey {
        case defaultLanguage = "default_language"
        case defaultMode = "default_mode"
        case autoTranscribeRecordings = "auto_transcribe_recordings"
        case automaticTranscriptionChoice = "automatic_transcription_choice"
        case lastExplicitMode = "last_explicit_mode"
        case defaultVocabularyProfileID = "default_vocabulary_profile_id"
        case defaultContextID = "default_context_id"
        case recordingQuality = "recording_quality"
        case showTimestamps = "show_timestamps"
        case keepScreenAwakeWhileTranscribing = "keep_screen_awake_while_transcribing"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        defaultLanguage = try values.decodeIfPresent(String.self, forKey: .defaultLanguage) ?? "en-US"
        defaultMode = try values.decodeIfPresent(TranscriptionMode.self, forKey: .defaultMode) ?? .fast
        autoTranscribeRecordings = try values.decodeIfPresent(Bool.self, forKey: .autoTranscribeRecordings) ?? false
        automaticTranscriptionChoice = try values.decodeIfPresent(AutomaticTranscriptionChoice.self, forKey: .automaticTranscriptionChoice) ?? .useDefault
        lastExplicitMode = try values.decodeIfPresent(TranscriptionMode.self, forKey: .lastExplicitMode)
        defaultVocabularyProfileID = try values.decodeIfPresent(String.self, forKey: .defaultVocabularyProfileID) ?? VocabularyProfile.general.id
        defaultContextID = try values.decodeIfPresent(String.self, forKey: .defaultContextID) ?? "general"
        recordingQuality = try values.decodeIfPresent(String.self, forKey: .recordingQuality) ?? "lecture"
        showTimestamps = try values.decodeIfPresent(Bool.self, forKey: .showTimestamps) ?? true
        keepScreenAwakeWhileTranscribing = try values.decodeIfPresent(Bool.self, forKey: .keepScreenAwakeWhileTranscribing) ?? true
    }

    var defaultPreset: TranscriptionPreset {
        get { TranscriptionPreset(mode: defaultMode) }
        set { defaultMode = newValue.mode }
    }

    var lastExplicitPreset: TranscriptionPreset? {
        get { lastExplicitMode.map(TranscriptionPreset.init(mode:)) }
        set { lastExplicitMode = newValue?.mode }
    }
}
