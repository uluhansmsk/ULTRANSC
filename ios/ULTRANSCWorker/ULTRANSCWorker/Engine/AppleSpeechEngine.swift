import AVFAudio
import CoreMedia
import Foundation
import Speech

actor AppleSpeechEngine: TranscriptionEngine {
    nonisolated let identifier = "apple-speech"
    private var analyzer: SpeechAnalyzer?

    func transcribe(
        audioURL: URL,
        request: TranscriptionRequest,
        progress: @escaping @Sendable (EngineProgress) -> Void
    ) async throws -> EngineTranscript {
        guard SpeechTranscriber.isAvailable else {
            throw WorkerError.unsupportedDevice
        }
        let requestedLocale = Locale(identifier: request.language)
        guard let supportedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
            throw WorkerError.unsupportedLocale(request.language)
        }

        let transcriber = SpeechTranscriber(
            locale: supportedLocale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )
        progress(.preparingAssets)
        try await AppleSpeechAssets.ensure(for: transcriber, progress: progress)
        try Task.checkCancellation()

        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
        let session = SpeechAnalyzer(modules: [transcriber], options: options)
        if !request.vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = request.vocabulary
            try await session.setContext(context)
        }
        analyzer = session

        let resultsTask = Task { () throws -> EngineTranscript in
            var finalized: [TimedText] = []
            var diagnostics: [EngineOutputResult] = []
            for try await result in transcriber.results {
                try Task.checkCancellation()
                guard result.isFinal else { continue }
                let start = result.range.start.seconds
                let end = result.range.end.seconds
                let text = String(result.text.characters)
                finalized.append(TimedText(startSeconds: start, endSeconds: end, text: text))
                diagnostics.append(EngineOutputResult(
                    startMs: max(0, Int((start * 1_000).rounded())),
                    endMs: max(0, Int((end * 1_000).rounded())),
                    chosenText: text,
                    alternatives: result.alternatives.map { String($0.characters) }
                ))
                progress(.transcribing(finalizedAudioMs: max(0, Int((end * 1_000).rounded()))))
            }
            return EngineTranscript(
                language: supportedLocale.identifier(.bcp47),
                segments: finalized,
                diagnostics: diagnostics
            )
        }

        do {
            let audioFile = try AVAudioFile(forReading: audioURL)
            if try await session.analyzeSequence(from: audioFile) != nil {
                progress(.finalizing)
                try await session.finalizeAndFinishThroughEndOfInput()
            } else {
                await session.cancelAndFinishNow()
            }
            let transcript = try await resultsTask.value
            analyzer = nil
            return transcript
        } catch {
            resultsTask.cancel()
            await session.cancelAndFinishNow()
            analyzer = nil
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw WorkerError.analysisFailed(error.localizedDescription)
        }
    }

    func cancel() async {
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
    }

}
