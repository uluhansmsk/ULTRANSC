import Foundation

enum EngineProgress: Sendable, Equatable {
    case preparingAssets
    case downloadingAssets(Double)
    case transcribing(finalizedAudioMs: Int)
    case transcribingFraction(Double)
    case finalizing
}

struct EngineTranscript: Sendable, Equatable {
    let language: String
    let segments: [TimedText]
    let diagnostics: [EngineOutputResult]
    let runtime: EngineRuntimeDetails?

    init(
        language: String,
        segments: [TimedText],
        diagnostics: [EngineOutputResult],
        runtime: EngineRuntimeDetails? = nil
    ) {
        self.language = language
        self.segments = segments
        self.diagnostics = diagnostics
        self.runtime = runtime
    }
}

protocol TranscriptionEngine: Sendable {
    var identifier: String { get }
    func transcribe(
        audioURL: URL,
        request: TranscriptionRequest,
        progress: @escaping @Sendable (EngineProgress) -> Void
    ) async throws -> EngineTranscript
    func cancel() async
}
