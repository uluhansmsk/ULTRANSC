import AVFoundation
import AudioToolbox
import Foundation

struct WhisperAudio: Sendable {
    let samples: [Float]
    let sampleRate: Double
    let channels: Int
    var durationMs: Int { Int((Double(samples.count) / sampleRate * 1_000).rounded()) }
}

enum WhisperAudioDecoder {
    static let sampleRate = 16_000.0

    static func decode(_ url: URL) async throws -> WhisperAudio {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ULTRANSCContractError.invalid("The source has no readable audio track.")
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ULTRANSCContractError.invalid("AVFoundation cannot convert this audio to 16 kHz mono PCM.") }
        reader.add(output)
        guard reader.startReading() else {
            throw ULTRANSCContractError.invalid(reader.error?.localizedDescription ?? "Audio decoding could not start.")
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        var samples: [Float] = []
        if let duration = try? await asset.load(.duration).seconds,
           duration.isFinite, duration > 0, duration <= 6 * 60 * 60 {
            samples.reserveCapacity(Int((duration * sampleRate).rounded(.up)))
        }
        while reader.status == .reading, let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let count = bytes / MemoryLayout<Float>.size
            let oldCount = samples.count
            samples.append(contentsOf: repeatElement(0, count: count))
            let status = samples.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: bytes,
                    destination: raw.baseAddress!.advanced(by: oldCount * MemoryLayout<Float>.size)
                )
            }
            guard status == kCMBlockBufferNoErr else {
                throw ULTRANSCContractError.invalid("PCM extraction failed with status \(status).")
            }
        }
        guard reader.status == .completed else {
            throw ULTRANSCContractError.invalid(reader.error?.localizedDescription ?? "Audio decoding stopped before EOF.")
        }
        guard !samples.isEmpty else { throw ULTRANSCContractError.invalid("The decoded audio is empty.") }
        return WhisperAudio(samples: samples, sampleRate: sampleRate, channels: 1)
    }
}
