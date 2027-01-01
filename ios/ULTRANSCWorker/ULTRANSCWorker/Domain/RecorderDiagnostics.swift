import AVFoundation
import Foundation

enum RecorderSetupStage: String, Codable, CaseIterable, Sendable {
    case idle
    case permission
    case createDirectory = "create_recording_directory"
    case configureCategory = "configure_audio_session_category"
    case configureModeAndOptions = "configure_audio_session_mode_options"
    case activateSession = "activate_audio_session"
    case inspectRoute = "inspect_active_route"
    case validateDestination = "validate_output_destination"
    case constructSettings = "construct_recording_settings"
    case recorderInitialization = "AVAudioRecorder.init"
    case prepareToRecord
    case record
    case recording
}

struct RecorderSettingsPlan: Equatable, Sendable {
    let sampleRate: Double
    let channels: Int
    let bitRate: Int

    init(activeSampleRate: Double, activeInputChannels: Int, bitRate: Int = 96_000) throws {
        guard activeSampleRate.isFinite, activeSampleRate >= 8_000, activeSampleRate <= 192_000 else {
            throw RecorderConfigurationError.invalidSampleRate(activeSampleRate)
        }
        guard activeInputChannels > 0 else { throw RecorderConfigurationError.noInputChannels }
        sampleRate = activeSampleRate
        channels = 1
        self.bitRate = bitRate
    }

    func settings(minimal: Bool) -> [String: Any] {
        var values: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels
        ]
        if !minimal {
            values[AVEncoderBitRateKey] = bitRate
            values[AVEncoderAudioQualityKey] = AVAudioQuality.high.rawValue
        }
        return values
    }

    func description(minimal: Bool) -> String {
        "AAC-LC, mono, \(sampleRate.formatted()) Hz" + (minimal ? ", system encoder defaults" : ", \(bitRate) bps, high quality")
    }
}

enum RecorderConfigurationError: LocalizedError, Equatable {
    case invalidSampleRate(Double)
    case noInputChannels
    case invalidDestination(String)
    case prepareReturnedFalse
    case recordReturnedFalse

    var errorDescription: String? {
        switch self {
        case .invalidSampleRate(let value): "The active input reported an invalid sample rate (\(value))."
        case .noInputChannels: "The active audio route has no input channels."
        case .invalidDestination(let reason): "The recording destination is invalid: \(reason)."
        case .prepareReturnedFalse: "AVAudioRecorder.prepareToRecord returned false."
        case .recordReturnedFalse: "AVAudioRecorder.record returned false."
        }
    }
}

enum RecorderDestinationValidator {
    static func validate(_ url: URL, fileManager: FileManager = .default) throws {
        guard url.isFileURL else { throw RecorderConfigurationError.invalidDestination("not a file URL") }
        guard url.pathExtension.lowercased() == "m4a" else { throw RecorderConfigurationError.invalidDestination("expected an .m4a file") }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw RecorderConfigurationError.invalidDestination("parent directory is missing")
        }
        guard fileManager.isWritableFile(atPath: url.deletingLastPathComponent().path) else {
            throw RecorderConfigurationError.invalidDestination("parent directory is not writable")
        }
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
    }
}

enum RecorderStartValidator {
    static func validate(prepareSucceeded: Bool, recordSucceeded: Bool) throws {
        guard prepareSucceeded else { throw RecorderConfigurationError.prepareReturnedFalse }
        guard recordSucceeded else { throw RecorderConfigurationError.recordReturnedFalse }
    }
}

enum RecorderNotificationParser {
    static func unsigned(_ value: Any?) -> UInt? {
        if let number = value as? NSNumber { return number.uintValue }
        return value as? UInt
    }
}

struct RecorderDiagnostic: Equatable, Sendable {
    var stage: RecorderSetupStage = .idle
    var osStatus: Int?
    var message: String?
    var category = "unset"
    var mode = "unset"
    var sampleRate: Double = 0
    var inputChannels = 0
    var currentInput = "none"
    var route = "none"
    var availableInputs: [String] = []
    var recorderSettings = "not constructed"
    var destinationFilename: String?
    var usedFallback = false

    var technicalSummary: String {
        [
            "Stage: \(stage.rawValue)",
            "OSStatus: \(osStatus.map(String.init) ?? "none")",
            "Error: \(message ?? "none")",
            "Session: category=\(category), mode=\(mode), sampleRate=\(sampleRate), inputChannels=\(inputChannels)",
            "Input: \(currentInput)",
            "Route: \(route)",
            "Available inputs: \(availableInputs.joined(separator: ", "))",
            "Recorder settings: \(recorderSettings)",
            "Destination: \(destinationFilename ?? "unset")",
            "Fallback: \(usedFallback)"
        ].joined(separator: "\n")
    }
}

struct RecorderLifecycleDiagnostic: Identifiable, Equatable, Sendable {
    let id: UUID
    let at: String
    let event: String
    let recorderState: RecorderState
    let category: String
    let mode: String
    let sampleRate: Double
    let inputChannels: Int
    let input: String
    let route: String
    let playerPlaying: Bool?
    let transcriptionActive: Bool?

    init(
        at: String, event: String, recorderState: RecorderState,
        category: String, mode: String, sampleRate: Double,
        inputChannels: Int, input: String, route: String,
        playerPlaying: Bool? = nil, transcriptionActive: Bool? = nil
    ) {
        id = UUID()
        self.at = at
        self.event = event
        self.recorderState = recorderState
        self.category = category
        self.mode = mode
        self.sampleRate = sampleRate
        self.inputChannels = inputChannels
        self.input = input
        self.route = route
        self.playerPlaying = playerPlaying
        self.transcriptionActive = transcriptionActive
    }
}
