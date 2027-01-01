import Foundation
import Testing
@testable import ULTRANSCContract

struct MediaDurationTests {
    @Test(arguments: ["duration.wav", "duration.m4a", "duration-vbr.mp3"])
    func preciseContainerDurationAcrossSupportedFormats(filename: String) async throws {
        let ext = URL(fileURLWithPath: filename).pathExtension
        let base = String(filename.dropLast(ext.count + 1))
        let url = try #require(Bundle.module.url(forResource: base, withExtension: ext))
        let duration = try await MediaDuration.milliseconds(for: url)
        #expect(abs(duration - 4_250) <= 150)
    }

    @Test func analyzerExtentCanNeverBeClippedByAnUnderestimate() {
        #expect(MediaDuration.resolved(containerMs: 367_100, analyzedEndMs: 386_700) == 386_700)
        #expect(MediaDuration.resolved(containerMs: 386_700, analyzedEndMs: 367_100) == 386_700)
    }
}
