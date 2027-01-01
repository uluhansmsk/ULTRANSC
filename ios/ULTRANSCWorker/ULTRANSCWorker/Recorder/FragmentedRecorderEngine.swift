// AVFoundation's writer/capture classes are confined to `queue` below. Their
// Objective-C declarations do not yet express that confinement as Sendable.
@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Common identity for recorder implementations. The shipping recorder remains
/// `LectureRecorder`; the fragmented implementation is intentionally not user-selectable.
protocol RecordingEngine: AnyObject {
    var backend: RecordingBackend { get }
}

extension LectureRecorder: RecordingEngine {}

/// An isolated crash-recovery experiment. It writes AAC into fragmented MOV
/// using documented capture and AVAssetWriter APIs. It is not used by the app's
/// Record button until physical-device quality, power, interruption, and crash
/// recovery testing is complete.
final class FragmentedRecorderEngine: NSObject, RecordingEngine, @unchecked Sendable {
    let backend: RecordingBackend = .fragmentedAssetWriter
    let initialFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
    let fragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

    private let captureSession = AVCaptureSession()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "com.ultransc.fragmented-recorder")
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var beganSession = false
    private(set) var outputURL: URL?

    func start(at url: URL, sampleRate: Double, channels: Int = 1, bitRate: Int = 96_000) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: FragmentedRecorderError.unavailable)
                    return
                }
                do {
                    try self.configure(url: url, sampleRate: sampleRate, channels: channels, bitRate: bitRate)
                    self.captureSession.startRunning()
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self, let writer = self.writer, let input = self.writerInput else {
                    continuation.resume(throwing: FragmentedRecorderError.notRecording)
                    return
                }
                self.captureSession.stopRunning()
                input.markAsFinished()
                writer.finishWriting { [weak self] in
                    self?.queue.async { [weak self] in
                        guard let self, let writer = self.writer else {
                            continuation.resume(throwing: FragmentedRecorderError.unavailable)
                            return
                        }
                        let completed = writer.status == .completed
                        let failureMessage = writer.error?.localizedDescription
                        if completed { continuation.resume(returning: ()) }
                        else if let failureMessage {
                            continuation.resume(throwing: FragmentedRecorderError.writerFailure(failureMessage))
                        } else {
                            continuation.resume(throwing: FragmentedRecorderError.writerFailed)
                        }
                        self.writer = nil
                        self.writerInput = nil
                        self.beganSession = false
                    }
                }
            }
        }
    }

    private func configure(url: URL, sampleRate: Double, channels: Int, bitRate: Int) throws {
        guard !captureSession.isRunning else { throw FragmentedRecorderError.alreadyRecording }
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw FragmentedRecorderError.noInput }

        captureSession.beginConfiguration()
        defer { captureSession.commitConfiguration() }
        for input in captureSession.inputs { captureSession.removeInput(input) }
        for output in captureSession.outputs { captureSession.removeOutput(output) }

        let deviceInput = try AVCaptureDeviceInput(device: device)
        guard captureSession.canAddInput(deviceInput) else { throw FragmentedRecorderError.cannotAddInput }
        captureSession.addInput(deviceInput)
        guard captureSession.canAddOutput(audioOutput) else { throw FragmentedRecorderError.cannotAddOutput }
        captureSession.addOutput(audioOutput)
        audioOutput.setSampleBufferDelegate(self, queue: queue)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = fragmentInterval
        writer.initialMovieFragmentInterval = initialFragmentInterval
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: max(1, channels),
            AVEncoderBitRateKey: bitRate
        ]
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        writerInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(writerInput) else { throw FragmentedRecorderError.cannotAddWriterInput }
        writer.add(writerInput)
        guard writer.startWriting() else { throw writer.error ?? FragmentedRecorderError.writerFailed }
        self.writer = writer
        self.writerInput = writerInput
        outputURL = url
        beganSession = false
    }
}

extension FragmentedRecorderEngine: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let writer,
              let writerInput,
              writer.status == .writing else { return }
        if !beganSession {
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            beganSession = true
        }
        if writerInput.isReadyForMoreMediaData, !writerInput.append(sampleBuffer) {
            captureSession.stopRunning()
        }
    }
}

enum FragmentedRecorderError: LocalizedError {
    case unavailable, notRecording, alreadyRecording, noInput, cannotAddInput
    case cannotAddOutput, cannotAddWriterInput, writerFailed
    case writerFailure(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "The experimental recorder became unavailable."
        case .notRecording: "The experimental recorder is not active."
        case .alreadyRecording: "The experimental recorder is already active."
        case .noInput: "No audio capture device is available."
        case .cannotAddInput: "The audio input could not be added to the capture session."
        case .cannotAddOutput: "The audio output could not be added to the capture session."
        case .cannotAddWriterInput: "The AAC input could not be added to the fragmented writer."
        case .writerFailed: "The fragmented media writer failed."
        case .writerFailure(let message): "The fragmented media writer failed: \(message)"
        }
    }
}
