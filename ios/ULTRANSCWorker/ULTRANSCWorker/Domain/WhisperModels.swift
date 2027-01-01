import Foundation

struct WhisperModel: Codable, Equatable, Identifiable, Sendable {
    let id: WhisperModelID
    let displayName: String
    let filename: String
    let expectedBytes: Int64
    let sha256: String
    let quantization: String
    let downloadURL: URL

    var coreMLEncoderDirectoryName: String {
        filename.replacingOccurrences(of: ".bin", with: "-encoder.mlmodelc")
    }

    static let smallEnglish = WhisperModel(
        id: .smallEnglish, displayName: "Whisper Small (English)", filename: "ggml-small.en.bin",
        expectedBytes: 487_614_201,
        sha256: "c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d",
        quantization: "f16",
        downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin")!
    )

    static let mediumEnglish = WhisperModel(
        id: .mediumEnglish, displayName: "Whisper Medium (English)", filename: "ggml-medium.en.bin",
        expectedBytes: 1_533_774_781,
        sha256: "cc37e93478338ec7700281a7ac30a10128929eb8f427dda2e865faa8f6da4356",
        quantization: "f16",
        downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.en.bin")!
    )

    static let supported = [smallEnglish, mediumEnglish]

    static func specification(for id: WhisperModelID) -> WhisperModel {
        supported.first(where: { $0.id == id })!
    }
}

struct WhisperModelStatus: Equatable, Identifiable, Sendable {
    var id: WhisperModelID { model.id }
    let model: WhisperModel
    let installed: Bool
    let coreMLEncoderInstalled: Bool
    let actualBytes: Int64?
}

struct WhisperModelPreflight: Equatable, Sendable {
    let model: WhisperModel
    let url: URL
    let exists: Bool
    let isRegularFile: Bool
    let actualBytes: Int64?
    let hashStatus: WhisperHashStatus

    var isVerified: Bool {
        exists && isRegularFile && actualBytes == model.expectedBytes && hashStatus == .verified
    }
}

struct WhisperVADModel: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let displayName: String
    let filename: String
    let expectedBytes: Int64
    let sha256: String
    let downloadURL: URL

    static let sileroV620 = WhisperVADModel(
        id: "silero-v6.2.0",
        displayName: "Whisper VAD (Silero 6.2.0)",
        filename: "ggml-silero-v6.2.0.bin",
        expectedBytes: 885_098,
        sha256: "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987",
        downloadURL: URL(string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin")!
    )
}

struct WhisperVADModelStatus: Equatable, Sendable {
    let model: WhisperVADModel
    let installed: Bool
    let actualBytes: Int64?
}

struct WhisperVADModelPreflight: Equatable, Sendable {
    let model: WhisperVADModel
    let url: URL
    let exists: Bool
    let isRegularFile: Bool
    let actualBytes: Int64?
    let hashStatus: WhisperHashStatus

    var isVerified: Bool {
        exists && isRegularFile && actualBytes == model.expectedBytes && hashStatus == .verified
    }
}

struct WhisperVADParametersRecord: Codable, Equatable, Sendable {
    let threshold: Float
    let minSpeechDurationMs: Int32
    let minSilenceDurationMs: Int32
    let maxSpeechDurationSeconds: Float?
    let speechPadMs: Int32
    let samplesOverlap: Float

    enum CodingKeys: String, CodingKey {
        case threshold
        case minSpeechDurationMs = "min_speech_duration_ms"
        case minSilenceDurationMs = "min_silence_duration_ms"
        case maxSpeechDurationSeconds = "max_speech_duration_seconds"
        case speechPadMs = "speech_pad_ms"
        case samplesOverlap = "samples_overlap"
    }
}

enum WhisperRuntimeLog {
    static func metalCompiled(systemInfo: String?) -> Bool {
        systemInfo?.range(of: "Metal :", options: .caseInsensitive) != nil
    }

    static func metalActive(in messages: [String]) -> Bool? {
        messages.contains { $0.localizedCaseInsensitiveContains("using Metal backend") } ? true : nil
    }

    static func coreMLLoaded(in messages: [String]) -> Bool {
        messages.contains { $0.localizedCaseInsensitiveContains("Core ML model loaded") }
    }
}

struct WhisperNativeSegment: Equatable, Sendable {
    let startCentiseconds: Int64
    let endCentiseconds: Int64
    let text: String
}

enum WhisperSegmentAdapter {
    static func timedText(_ segments: [WhisperNativeSegment]) -> [TimedText] {
        segments.map {
            TimedText(
                startSeconds: max(0, Double($0.startCentiseconds) / 100),
                endSeconds: max(0, Double($0.endCentiseconds) / 100),
                text: $0.text
            )
        }
    }
}

enum WhisperAudioContract {
    static let sampleRate = 16_000.0
    static let channels = 1

    static func validationError(samples: [Float], sampleRate: Double, channels: Int) -> String? {
        guard sampleRate == self.sampleRate else { return "Whisper audio must be exactly 16 kHz Float32 PCM." }
        guard channels == self.channels else { return "Whisper audio must be mono." }
        guard !samples.isEmpty else { return "The decoded Whisper PCM buffer is empty." }
        guard samples.allSatisfy(\.isFinite) else { return "The decoded Whisper PCM buffer contains NaN or infinite samples." }
        guard samples.count <= Int(Int32.max) else { return "The decoded audio exceeds whisper.cpp's sample-count limit." }
        return nil
    }
}
