import Foundation
import Speech
import UIKit

@MainActor
final class LegacyWorkerViewModel: ObservableObject {
    enum LanguageChoice: String, CaseIterable, Identifiable {
        case english = "en-US"
        case italian = "it-IT"

        var id: String { rawValue }
        var title: String { self == .english ? "English" : "Italian" }
    }

    @Published var selectedSource: LegacyImportedSource?
    @Published var language: LanguageChoice = .english
    @Published var status = "Select an audio file to begin."
    @Published var finalizedAudioMs = 0
    @Published var elapsedMs = 0
    @Published var assetDownloadFraction: Double?
    @Published var isImporting = false
    @Published var isTranscribing = false
    @Published var completedBundle: LegacyCompletedBundle?
    @Published var errorMessage: String?

    private let importer = LegacySourceImporter()
    private let engine = AppleSpeechEngine()
    private let writer = LegacyBundleWriter()
    private var transcriptionTask: Task<Void, Never>?
    private var elapsedTask: Task<Void, Never>?

    func importSelection(_ url: URL) {
        guard !isTranscribing else { return }
        isImporting = true
        errorMessage = nil
        completedBundle = nil
        status = "Copying audio into app-local storage…"
        Task {
            do {
                selectedSource = try await importer.importFile(from: url)
                status = "Ready to transcribe."
            } catch {
                selectedSource = nil
                show(error)
            }
            isImporting = false
        }
    }

    func start() {
        guard let source = selectedSource, !isTranscribing else { return }
        errorMessage = nil
        completedBundle = nil
        finalizedAudioMs = 0
        elapsedMs = 0
        assetDownloadFraction = nil
        isTranscribing = true
        status = "Checking Speech access…"
        let previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true

        transcriptionTask = Task {
            defer {
                UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
                elapsedTask?.cancel()
                elapsedTask = nil
                isTranscribing = false
                transcriptionTask = nil
            }
            let started = Date()
            beginElapsedUpdates(from: started)
            do {
                try await requestSpeechAuthorization()
                let job = TranscriptionJob(
                    jobID: source.jobID,
                    createdAt: RFC3339.string(from: started),
                    language: language.rawValue,
                    source: SourceDescription(
                        origin: "ipad_files",
                        file: source.bundleFilename,
                        originalFilename: source.originalFilename,
                        bytes: source.byteCount,
                        sha256: source.sha256,
                        recordedAt: nil
                    )
                )
                try ContractValidation.validate(job)
                let transcript = try await engine.transcribe(
                    audioURL: source.localURL,
                    request: TranscriptionRequest(language: job.language, mode: .fast, academic: nil, vocabulary: job.vocabulary ?? [])
                ) { [weak self] update in
                    Task { @MainActor in self?.apply(update) }
                }
                try Task.checkCancellation()
                let segments = try SegmentNormalizer.normalize(transcript.segments, sourceDurationMs: source.durationMs)
                let completed = Date()
                let processingMs = max(0, Int((completed.timeIntervalSince(started) * 1_000).rounded()))
                let result = TranscriptionResult(
                    jobID: job.jobID,
                    language: transcript.language,
                    engine: EngineIdentity(id: engine.identifier, version: nil),
                    source: ResultSource(
                        file: source.bundleFilename,
                        durationMs: source.durationMs,
                        bytes: source.byteCount,
                        sha256: source.sha256
                    ),
                    segments: segments,
                    metrics: ProcessingMetrics(
                        startedAt: RFC3339.string(from: started),
                        completedAt: RFC3339.string(from: completed),
                        processingMs: processingMs
                    )
                )
                try ContractValidation.validate(result)
                let benchmark = makeBenchmark(
                    source: source,
                    processingMs: processingMs,
                    locale: transcript.language,
                    success: true,
                    failure: nil
                )
                completedBundle = try await writer.write(job: job, result: result, benchmark: benchmark)
                finalizedAudioMs = source.durationMs
                status = "Transcription completed. Export the result bundle."
            } catch is CancellationError {
                let processingMs = max(0, Int((Date().timeIntervalSince(started) * 1_000).rounded()))
                try? await writer.writeFailure(makeBenchmark(
                    source: source,
                    processingMs: processingMs,
                    locale: language.rawValue,
                    success: false,
                    failure: "cancelled"
                ))
                status = "Cancelled. The imported audio remains available for retry."
            } catch {
                let processingMs = max(0, Int((Date().timeIntervalSince(started) * 1_000).rounded()))
                try? await writer.writeFailure(makeBenchmark(
                    source: source,
                    processingMs: processingMs,
                    locale: language.rawValue,
                    success: false,
                    failure: error.localizedDescription
                ))
                show(error)
            }
        }
    }

    func cancel() {
        guard isTranscribing else { return }
        status = "Cancelling…"
        transcriptionTask?.cancel()
        Task { await engine.cancel() }
    }

    private func requestSpeechAuthorization() async throws {
        let current = SFSpeechRecognizer.authorizationStatus()
        let status: SFSpeechRecognizerAuthorizationStatus
        if current == .notDetermined {
            status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        } else {
            status = current
        }
        guard status == .authorized else {
            throw ULTRANSCContractError.invalid("Allow Speech Recognition in Settings to transcribe on device.")
        }
    }

    private func apply(_ progress: EngineProgress) {
        switch progress {
        case .preparingAssets:
            status = "Preparing the on-device Speech model…"
            assetDownloadFraction = nil
        case .downloadingAssets(let fraction):
            status = "Downloading the on-device Speech model…"
            assetDownloadFraction = fraction
        case .transcribing(let finalized):
            status = "Transcribing locally with Apple Speech…"
            assetDownloadFraction = nil
            finalizedAudioMs = max(finalizedAudioMs, finalized)
        case .transcribingFraction(let fraction):
            status = "Transcribing locally…"
            assetDownloadFraction = SafeProgress.fraction(fraction).value
        case .finalizing:
            status = "Finalizing Apple Speech results…"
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

    private func makeBenchmark(
        source: LegacyImportedSource,
        processingMs: Int,
        locale: String,
        success: Bool,
        failure: String?
    ) -> LegacyBenchmarkRecord {
        LegacyBenchmarkRecord(
            jobID: source.jobID,
            sourceDurationMs: source.durationMs,
            processingMs: processingMs,
            realTimeFactor: source.durationMs > 0 ? Double(processingMs) / Double(source.durationMs) : 0,
            locale: locale,
            engine: engine.identifier,
            device: UIDevice.current.model,
            system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            success: success,
            failure: failure
        )
    }

    private func show(_ error: Error) {
        if let workerError = error as? WorkerError {
            errorMessage = workerError.localizedDescription
        } else {
            errorMessage = error.localizedDescription
        }
        status = "Unable to complete transcription."
    }
}

typealias WorkerViewModel = LegacyWorkerViewModel
