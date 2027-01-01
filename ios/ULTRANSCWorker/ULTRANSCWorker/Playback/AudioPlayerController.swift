import AVFoundation
import Foundation

@MainActor
final class AudioPlayerController: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs = 0
    @Published private(set) var durationMs = 0
    @Published var rate: Float = 1 { didSet { if isPlaying { player?.rate = rate } } }
    @Published private(set) var errorMessage: String?
    var canStartPlayback: (@MainActor () -> Bool)?

    private var player: AVAudioPlayer?
    private var timer: Timer?

    func load(_ url: URL) {
        stop()
        do {
            let value = try AVAudioPlayer(contentsOf: url)
            value.enableRate = true
            value.prepareToPlay()
            player = value
            durationMs = Int((value.duration * 1_000).rounded())
            positionMs = 0
            errorMessage = nil
        } catch { errorMessage = "This audio cannot be played. \(error.localizedDescription)" }
    }

    func toggle() { isPlaying ? pause() : play() }
    func play() {
        guard let player else { return }
        guard canStartPlayback?() != false else {
            errorMessage = "Playback is unavailable while a recording is active. Stop the recording first."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            player.rate = rate
            guard player.play() else {
                errorMessage = "Playback could not start."
                return
            }
            errorMessage = nil
            isPlaying = true
            startTimer()
        } catch {
            errorMessage = "Playback could not start. \(error.localizedDescription)"
        }
    }
    func pause() { player?.pause(); isPlaying = false; stopTimer() }
    func stop() { player?.stop(); player = nil; isPlaying = false; positionMs = 0; durationMs = 0; stopTimer() }
    func seek(milliseconds: Int) {
        guard let player else { return }
        let bounded = min(max(0, milliseconds), durationMs)
        player.currentTime = Double(bounded) / 1_000
        positionMs = bounded
    }
    func skip(seconds: Int) { seek(milliseconds: positionMs + seconds * 1_000) }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.positionMs = Int((player.currentTime * 1_000).rounded())
                if !player.isPlaying { self.isPlaying = false; self.stopTimer() }
            }
        }
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }
}
