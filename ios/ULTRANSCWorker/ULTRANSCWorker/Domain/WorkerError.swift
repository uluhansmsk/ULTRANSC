import Foundation

enum WorkerError: LocalizedError {
    case unsupportedFormat
    case unsupportedDevice
    case unsupportedLocale(String)
    case assetUnavailable
    case assetDownloadFailed(String)
    case unreadableAudio(String)
    case insufficientStorage
    case analysisFailed(String)
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: "Choose an M4A, WAV, or MP3 audio file."
        case .unsupportedDevice: "Apple Speech transcription is unavailable on this device."
        case .unsupportedLocale(let locale): "Apple Speech does not support \(locale) on this device."
        case .assetUnavailable: "The required on-device Speech model is unavailable. Check storage and try again."
        case .assetDownloadFailed: "The Speech model could not be downloaded. Check your connection and storage, then retry."
        case .unreadableAudio: "The selected audio could not be read. Try exporting it as M4A, WAV, or MP3."
        case .insufficientStorage: "There is not enough local storage to import this recording."
        case .analysisFailed: "Apple Speech could not finish this recording. The local copy was kept for retry."
        case .exportFailed: "The ULTRANSC result bundle could not be created."
        }
    }

    var diagnostic: String? {
        switch self {
        case .assetDownloadFailed(let value), .unreadableAudio(let value),
             .analysisFailed(let value), .exportFailed(let value): value
        default: nil
        }
    }
}
