import Foundation

enum RecorderState: String, Codable, CaseIterable, Sendable {
    case idle, preparing, recording, paused, interrupted, stopping, finalizing, completed, failed

    func canTransition(to next: RecorderState) -> Bool {
        switch (self, next) {
        case (.idle, .preparing),
             (.preparing, .recording), (.preparing, .failed),
             (.recording, .paused), (.recording, .interrupted), (.recording, .stopping), (.recording, .failed),
             (.paused, .recording), (.paused, .interrupted), (.paused, .stopping), (.paused, .failed),
             (.interrupted, .recording), (.interrupted, .paused), (.interrupted, .stopping), (.interrupted, .failed),
             (.stopping, .finalizing), (.stopping, .failed),
             (.finalizing, .completed), (.finalizing, .failed),
             (.completed, .idle), (.failed, .idle): true
        default: false
        }
    }
}

/// What to do with a recording when a call, alarm or Siri stops interrupting it.
enum InterruptionRecovery: Equatable, Sendable {
    case resume
    case stayPaused

    /// The system's "should resume" hint never overrides a pause the user chose.
    static func decide(stateBeforeInterruption: RecorderState, systemSuggestsResume: Bool) -> Self {
        stateBeforeInterruption == .recording && systemSuggestsResume ? .resume : .stayPaused
    }
}

enum RecordingEventKind: String, Codable, Sendable {
    case started = "recording_started"
    case paused = "recording_paused"
    case resumed = "recording_resumed"
    case interruptionStarted = "interruption_started"
    case interruptionEnded = "interruption_ended"
    case routeChanged = "input_route_changed"
    case stopped = "recording_stopped"
    case recovered = "recording_recovered"
    case failed = "recording_failed"
    case healthWarning = "recording_health_warning"
    case lowStorageStop = "low_storage_stop"
}

struct RecordingEvent: Codable, Equatable, Sendable {
    let at: String
    let kind: RecordingEventKind
    let detail: String?
}

struct ActiveRecordingSession: Codable, Equatable, Sendable {
    let schema: String
    let version: Int
    let sessionID: String
    let startedAt: String
    let temporaryFilename: String
    var state: RecorderState
    var elapsedMs: Int
    var inputName: String
    var contextID: String?
    var title: String?
    var actualSampleRate: Double?
    var actualInputChannels: Int?
    var recorderConfiguration: String?
    var lastCheckpoint: String?
    var recordingBackend: RecordingBackend?
    var currentFile: String?
    var fileBytes: Int64?
    var availableCapacityBytes: Int64?
    var audioSessionActive: Bool?
    var events: [RecordingEvent]

    init(
        sessionID: String, startedAt: String, temporaryFilename: String,
        state: RecorderState, inputName: String, contextID: String? = nil,
        title: String? = nil
    ) {
        schema = "ultransc.recording-session"
        version = 1
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.temporaryFilename = temporaryFilename
        self.state = state
        elapsedMs = 0
        self.inputName = inputName
        self.contextID = contextID
        self.title = title
        actualSampleRate = nil
        actualInputChannels = nil
        recorderConfiguration = nil
        lastCheckpoint = nil
        recordingBackend = .stableAudioRecorder
        currentFile = temporaryFilename
        fileBytes = nil
        availableCapacityBytes = nil
        audioSessionActive = nil
        events = []
    }

    enum CodingKeys: String, CodingKey {
        case schema, version, state, title, events
        case sessionID = "session_id"
        case startedAt = "started_at"
        case temporaryFilename = "temporary_filename"
        case elapsedMs = "elapsed_ms"
        case inputName = "input_name"
        case contextID = "context_id"
        case actualSampleRate = "actual_sample_rate"
        case actualInputChannels = "actual_input_channels"
        case recorderConfiguration = "recorder_configuration"
        case lastCheckpoint = "last_checkpoint"
        case recordingBackend = "recording_backend"
        case currentFile = "current_file"
        case fileBytes = "file_bytes"
        case availableCapacityBytes = "available_capacity_bytes"
        case audioSessionActive = "audio_session_active"
    }
}

struct RecoveredRecording: Identifiable, Equatable, Sendable {
    var id: String { session.sessionID }
    let session: ActiveRecordingSession
    let audioURL: URL
    let durationMs: Int
    let byteCount: Int
    let readability: RecordingReadability
}

enum RecordingReadability: Equatable, Sendable {
    case readable
    case unreadable(String)
}

struct FinalizedRecording: Equatable, Sendable {
    let session: ActiveRecordingSession
    let audioURL: URL
    let durationMs: Int
    let byteCount: Int
}

enum LectureRecordingFormat {
    static let channels = 1
    static let bitRate = 96_000
    static let estimatedBytesPerHour = bitRate / 8 * 3_600
}
