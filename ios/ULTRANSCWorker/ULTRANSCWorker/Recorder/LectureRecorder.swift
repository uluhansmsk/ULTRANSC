@preconcurrency import AVFoundation
import Foundation

@MainActor
final class LectureRecorder: NSObject, ObservableObject {
    let backend: RecordingBackend = .stableAudioRecorder
    @Published private(set) var state: RecorderState = .idle
    @Published private(set) var elapsedMs = 0
    @Published private(set) var level: Double = 0
    @Published private(set) var inputName = "No microphone"
    @Published private(set) var warning: String?
    @Published private(set) var failure: String?
    @Published private(set) var finalized: FinalizedRecording?
    @Published private(set) var diagnostic = RecorderDiagnostic()
    @Published private(set) var lifecycleDiagnostics: [RecorderLifecycleDiagnostic] = []
    @Published private(set) var health = RecordingHealthSnapshot()
    var onFinalized: ((FinalizedRecording) -> Void)?
    var onFailed: (() -> Void)?

    private let fileManager: FileManager
    private let root: URL
    private var recorder: AVAudioRecorder?
    private var session: ActiveRecordingSession?
    private var meterTimer: Timer?
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    private var stateBeforeInterruption: RecorderState = .idle
    private var lastCheckpoint = Date.distantPast
    private var activeAudioURL: URL?
    private var lastObservedBytes: Int64 = 0
    private var lastGrowthAt = Date()
    private var didStopForLowStorage = false
    private let healthPolicy = RecordingHealthPolicy.standard

    init(root: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        self.root = try AppPaths(root: root, fileManager: fileManager).activeRecordings
        super.init()
        try fileManager.createDirectory(at: self.root, withIntermediateDirectories: true)
        installObservers()
    }

    deinit {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let mediaResetObserver { NotificationCenter.default.removeObserver(mediaResetObserver) }
    }

    func start(title: String? = nil, contextID: String? = nil) async {
        if state == .failed || state == .completed { reset() }
        guard transition(to: .preparing) else { return }
        failure = nil; warning = nil; finalized = nil
        health = RecordingHealthSnapshot()
        didStopForLowStorage = false
        diagnostic = RecorderDiagnostic(stage: .permission)
        guard await AVAudioApplication.requestRecordPermission() else {
            fail("Microphone access is disabled. Open Settings to allow microphone access.", stage: .permission, error: nil)
            return
        }
        do {
            setStage(.createDirectory)
            let initialCapacity = RecordingCapacity.importantUsageBytes(at: root)
            guard healthPolicy.canStart(availableBytes: initialCapacity) else {
                throw RecorderFailure.insufficientStorage(initialCapacity ?? 0)
            }
            if healthPolicy.storageStatus(availableBytes: initialCapacity) == .warning {
                warning = "Storage is running low. Check available space before a long lecture."
            }
            let sessionID = try UUIDv7.generate()
            let directory = root.appending(path: sessionID, directoryHint: .isDirectory)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let audioURL = directory.appending(path: "recording.m4a")

            let audioSession = AVAudioSession.sharedInstance()
            setStage(.configureCategory)
            try audioSession.setCategory(.playAndRecord, options: [.allowBluetoothHFP])
            setStage(.configureModeAndOptions)
            try audioSession.setMode(.measurement)
            setStage(.activateSession)
            try audioSession.setActive(true)
            captureLifecycle("audio session activated")

            setStage(.inspectRoute)
            inputName = activeInputName(audioSession)
            updateRouteDiagnostic(audioSession)
            let plan = try RecorderSettingsPlan(
                activeSampleRate: audioSession.sampleRate,
                activeInputChannels: audioSession.inputNumberOfChannels
            )

            var marker = ActiveRecordingSession(
                sessionID: sessionID, startedAt: RFC3339.string(from: Date()),
                temporaryFilename: audioURL.lastPathComponent, state: .preparing,
                inputName: inputName, contextID: contextID, title: title
            )
            marker.actualSampleRate = plan.sampleRate
            marker.actualInputChannels = audioSession.inputNumberOfChannels
            marker.events.append(event(.started, detail: inputName))
            session = marker
            try checkpoint()

            setStage(.validateDestination)
            try RecorderDestinationValidator.validate(audioURL, fileManager: fileManager)
            diagnostic.destinationFilename = audioURL.lastPathComponent

            setStage(.constructSettings)
            var minimal = false
            diagnostic.recorderSettings = plan.description(minimal: false)
            let value: AVAudioRecorder
            do {
                value = try makePreparedRecorder(url: audioURL, settings: plan.settings(minimal: false))
            } catch {
                guard shouldUseFallback(after: error) else { throw error }
                minimal = true
                diagnostic.usedFallback = true
                diagnostic.recorderSettings = plan.description(minimal: true)
                try RecorderDestinationValidator.validate(audioURL, fileManager: fileManager)
                value = try makePreparedRecorder(url: audioURL, settings: plan.settings(minimal: true))
            }
            value.delegate = self
            value.isMeteringEnabled = true
            setStage(.record)
            guard value.record() else { throw RecorderConfigurationError.recordReturnedFalse }
            recorder = value
            activeAudioURL = audioURL
            lastObservedBytes = fileSize(at: audioURL)
            lastGrowthAt = Date()
            session?.recorderConfiguration = plan.description(minimal: minimal)
            try checkpoint()
            _ = transition(to: .recording)
            setStage(.recording)
            performHealthCheck()
            startMetering()
        } catch {
            fail("Recording couldn't start. Open Diagnostics for technical details.", stage: diagnostic.stage, error: error)
        }
    }

    func pause() {
        guard state == .recording else { return }
        recorder?.pause()
        append(.paused)
        _ = transition(to: .paused)
        checkpointNonfatal()
    }

    func recordAppContext(_ event: String, playerPlaying: Bool, transcriptionActive: Bool) {
        captureLifecycle(event, playerPlaying: playerPlaying, transcriptionActive: transcriptionActive)
    }

    func resume() {
        guard state == .paused, recorder?.record() == true else { return }
        append(.resumed)
        _ = transition(to: .recording)
        checkpointNonfatal()
    }

    func stop() {
        guard [.recording, .paused, .interrupted].contains(state) else { return }
        append(.stopped)
        _ = transition(to: .stopping)
        stopMetering()
        recorder?.stop()
    }

    func reset() {
        guard state == .completed || state == .failed else { return }
        finalized = nil; failure = nil; warning = nil; elapsedMs = 0; level = 0
        activeAudioURL = nil; recorder = nil; session = nil
        health = RecordingHealthSnapshot()
        _ = transition(to: .idle)
    }

    func recoverableRecordings() async -> [RecoveredRecording] {
        let directories = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var values: [RecoveredRecording] = []
        for directory in directories {
            guard let data = try? Data(contentsOf: directory.appending(path: "session.json")),
                  let marker = try? JSONDecoder().decode(ActiveRecordingSession.self, from: data) else { continue }
            if marker.sessionID == session?.sessionID, [.preparing, .recording, .paused, .interrupted, .stopping, .finalizing].contains(state) {
                continue
            }
            let audio = directory.appending(path: marker.temporaryFilename)
            guard fileManager.fileExists(atPath: audio.path) else { continue }
            let bytes = (try? audio.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard bytes > 0 else { continue }
            do {
                let duration = try await MediaDuration.milliseconds(for: audio)
                let readability: RecordingReadability = duration > 0 ? .readable : .unreadable("The audio duration could not be determined.")
                values.append(RecoveredRecording(session: marker, audioURL: audio, durationMs: max(0, duration), byteCount: bytes, readability: readability))
            } catch {
                values.append(RecoveredRecording(session: marker, audioURL: audio, durationMs: 0, byteCount: bytes, readability: .unreadable(error.localizedDescription)))
            }
        }
        return values.sorted { $0.session.startedAt > $1.session.startedAt }
    }

    func discardRecovered(_ value: RecoveredRecording) throws {
        let directory = value.audioURL.deletingLastPathComponent()
        guard directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { throw RecorderFailure.invalidRecovery }
        try fileManager.removeItem(at: directory)
    }

    func clearFinalizedSession(_ value: FinalizedRecording) {
        let directory = value.audioURL.deletingLastPathComponent()
        if directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL { try? fileManager.removeItem(at: directory) }
    }

    private func finalize(success: Bool) async {
        // A late delegate callback must not replace the original failure message.
        guard state != .failed else { return }
        guard let marker = session else { fail("The recording session could not be finalized."); return }
        guard success else { fail("The recorder stopped unexpectedly. The partial audio has been preserved."); return }
        guard transition(to: .finalizing) else {
            fail("The recorder finished from an unexpected state. The audio has been preserved for recovery.")
            return
        }
        let audio = root.appending(path: "\(marker.sessionID)/\(marker.temporaryFilename)")
        do {
            let duration = try await MediaDuration.milliseconds(for: audio)
            let bytes = try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard duration > 0, bytes > 0 else { throw RecorderFailure.empty }
            var finalMarker = marker
            finalMarker.state = .completed
            finalMarker.elapsedMs = duration
            session = finalMarker
            try checkpoint()
            let completed = FinalizedRecording(session: finalMarker, audioURL: audio, durationMs: duration, byteCount: bytes)
            finalized = completed
            _ = transition(to: .completed)
            recorder = nil
            activeAudioURL = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            onFinalized?(completed)
        } catch {
            fail("The audio was preserved, but finalization failed. \(error.localizedDescription)")
        }
    }

    private func installObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let type = RecorderNotificationParser.unsigned(note.userInfo?[AVAudioSessionInterruptionTypeKey])
            let options = RecorderNotificationParser.unsigned(note.userInfo?[AVAudioSessionInterruptionOptionKey]) ?? 0
            Task { @MainActor [weak self] in self?.handleInterruption(type: type, options: options) }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.handleRouteChange() } }
        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.handleMediaServicesReset() } }
    }

    /// After a reset the existing AVAudioRecorder is dead and can never resume.
    private func handleMediaServicesReset() {
        guard [.recording, .paused, .interrupted, .stopping].contains(state) else { return }
        captureLifecycle("media services reset")
        fail("Recording stopped because the iPad's audio system restarted. Look under recovered recordings for the audio saved so far.")
    }

    private func handleInterruption(type raw: UInt?, options rawOptions: UInt) {
        guard let raw,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began, state == .recording || state == .paused {
            stateBeforeInterruption = state
            append(.interruptionStarted)
            _ = transition(to: .interrupted)
            warning = "Recording was interrupted. Audio recorded so far remains on disk."
            checkpointNonfatal()
        } else if type == .ended, state == .interrupted {
            append(.interruptionEnded)
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
            let recovery = InterruptionRecovery.decide(
                stateBeforeInterruption: stateBeforeInterruption, systemSuggestsResume: shouldResume
            )
            if recovery == .resume, recorder?.record() == true { _ = transition(to: .recording); warning = nil }
            else { _ = transition(to: .paused); warning = "Interruption ended. Tap Resume when ready." }
            checkpointNonfatal()
        }
    }

    private func handleRouteChange() {
        let previous = inputName
        inputName = activeInputName(AVAudioSession.sharedInstance())
        guard inputName != previous else { return }
        append(.routeChanged, detail: "\(previous) → \(inputName)")
        warning = "Recording input changed from \(previous) to \(inputName)."
        captureLifecycle("route changed")
        checkpointNonfatal()
    }

    private func startMetering() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let recorder = self.recorder else { return }
                recorder.updateMeters()
                self.elapsedMs = max(0, Int((recorder.currentTime * 1_000).rounded()))
                self.level = min(1, max(0, (Double(recorder.averagePower(forChannel: 0)) + 60) / 60))
                self.session?.elapsedMs = self.elapsedMs
                if Date().timeIntervalSince(self.lastCheckpoint) >= 5 {
                    self.performHealthCheck()
                    self.checkpointNonfatal()
                }
            }
        }
    }

    private func stopMetering() { meterTimer?.invalidate(); meterTimer = nil; level = 0 }

    private func performHealthCheck(now: Date = Date()) {
        guard let audioURL = activeAudioURL else { return }
        let bytes = fileSize(at: audioURL)
        if bytes > lastObservedBytes {
            lastObservedBytes = bytes
            lastGrowthAt = now
        }
        let available = RecordingCapacity.importantUsageBytes(at: audioURL.deletingLastPathComponent())
        let expectsGrowth = state == .recording && elapsedMs >= Int(healthPolicy.stalledWriteInterval * 1_000)
        let sessionActive = recorder != nil && [.recording, .paused, .interrupted].contains(state)
        health = healthPolicy.health(
            now: now,
            fileExists: fileManager.fileExists(atPath: audioURL.path),
            fileBytes: bytes,
            availableBytes: available,
            lastGrowthAt: lastGrowthAt,
            expectsGrowth: expectsGrowth,
            audioSessionActive: sessionActive,
            route: inputName
        )
        if let message = health.message, warning != message {
            warning = message
            append(.healthWarning, detail: message)
        } else if health.status == .healthy,
                  warning?.contains("Storage") == true || warning?.contains("stopped growing") == true {
            warning = nil
        }
        if healthPolicy.storageStatus(availableBytes: available) == .critical, !didStopForLowStorage {
            didStopForLowStorage = true
            append(.lowStorageStop, detail: "available_bytes=\(available ?? -1)")
            stop()
        }
    }

    private func fileSize(at url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    private func activeInputName(_ value: AVAudioSession) -> String { value.currentRoute.inputs.first?.portName ?? "Unknown input" }
    private func setStage(_ stage: RecorderSetupStage) { diagnostic.stage = stage }

    private func updateRouteDiagnostic(_ value: AVAudioSession) {
        diagnostic.category = value.category.rawValue
        diagnostic.mode = value.mode.rawValue
        diagnostic.sampleRate = value.sampleRate
        diagnostic.inputChannels = value.inputNumberOfChannels
        diagnostic.currentInput = activeInputName(value)
        diagnostic.route = value.currentRoute.inputs.map { $0.portName }.joined(separator: ", ")
        diagnostic.availableInputs = (value.availableInputs ?? []).map { "\($0.portName) [\($0.portType.rawValue)]" }
    }

    private func makePreparedRecorder(url: URL, settings: [String: Any]) throws -> AVAudioRecorder {
        setStage(.recorderInitialization)
        let value = try AVAudioRecorder(url: url, settings: settings)
        setStage(.prepareToRecord)
        guard value.prepareToRecord() else { throw RecorderConfigurationError.prepareReturnedFalse }
        return value
    }

    private func shouldUseFallback(after error: Error) -> Bool {
        if error as? RecorderConfigurationError == .prepareReturnedFalse { return true }
        let value = error as NSError
        return value.domain == NSOSStatusErrorDomain && value.code == -50
    }
    private func event(_ kind: RecordingEventKind, detail: String? = nil) -> RecordingEvent { .init(at: RFC3339.string(from: Date()), kind: kind, detail: detail) }
    private func append(_ kind: RecordingEventKind, detail: String? = nil) { session?.events.append(event(kind, detail: detail)) }

    @discardableResult private func transition(to next: RecorderState) -> Bool {
        guard state.canTransition(to: next) else { return false }
        let previous = state
        state = next
        session?.state = next
        captureLifecycle("state \(previous.rawValue) → \(next.rawValue)")
        return true
    }

    private func captureLifecycle(
        _ event: String, playerPlaying: Bool? = nil, transcriptionActive: Bool? = nil
    ) {
        let audioSession = AVAudioSession.sharedInstance()
        lifecycleDiagnostics.append(RecorderLifecycleDiagnostic(
            at: RFC3339.string(from: Date()), event: event, recorderState: state,
            category: audioSession.category.rawValue, mode: audioSession.mode.rawValue,
            sampleRate: audioSession.sampleRate, inputChannels: audioSession.inputNumberOfChannels,
            input: activeInputName(audioSession),
            route: audioSession.currentRoute.inputs.map(\.portName).joined(separator: ", "),
            playerPlaying: playerPlaying, transcriptionActive: transcriptionActive
        ))
        if lifecycleDiagnostics.count > 40 {
            lifecycleDiagnostics.removeFirst(lifecycleDiagnostics.count - 40)
        }
    }

    private func checkpoint() throws {
        guard var marker = session else { return }
        marker.lastCheckpoint = RFC3339.string(from: Date())
        marker.recordingBackend = backend
        marker.currentFile = marker.temporaryFilename
        marker.fileBytes = health.fileBytes
        marker.availableCapacityBytes = health.availableCapacityBytes
        marker.audioSessionActive = health.audioSessionActive
        session = marker
        let directory = root.appending(path: marker.sessionID, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONFile.encode(marker).write(to: directory.appending(path: "session.json"), options: .atomic)
        lastCheckpoint = Date()
    }

    private func checkpointNonfatal() {
        do { try checkpoint() }
        catch {
            diagnostic.message = "Recording checkpoint failed: \(error.localizedDescription)"
            if warning == nil {
                warning = "Recording continues, but safety metadata could not be updated. Check available storage."
            }
        }
    }

    private func fail(_ message: String, stage: RecorderSetupStage? = nil, error: Error? = nil) {
        if let stage { diagnostic.stage = stage }
        if let error {
            let value = error as NSError
            diagnostic.message = error.localizedDescription
            if value.domain == NSOSStatusErrorDomain { diagnostic.osStatus = value.code }
        }
        stopMetering()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        failure = message; append(.failed, detail: message)
        _ = transition(to: .failed)
        try? checkpoint()
        onFailed?()
    }
}

extension LectureRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in await self?.finalize(success: flag) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in self?.fail("Recording failed. The partial audio remains available for recovery.", stage: .recording, error: error) }
    }
}

private enum RecorderFailure: LocalizedError {
    case empty, invalidRecovery, insufficientStorage(Int64)
    var errorDescription: String? {
        switch self {
        case .empty: "The completed recording contains no playable audio."
        case .invalidRecovery: "The recovered recording location is invalid."
        case .insufficientStorage(let bytes): "There is not enough free space to start recording (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) available)."
        }
    }
}
