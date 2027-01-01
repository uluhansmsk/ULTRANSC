import Foundation
import Testing
@testable import ULTRANSCContract

struct VocabularyProfileTests {
    @Test func normalizationIsStableUnicodeAwareAndBounded() {
        let profile = VocabularyProfile(
            id: "custom", name: "Custom",
            terms: ["  Jacobian  ", "jacobian", "", "  ", "énergie", "Energie", "directional   derivative"]
        )
        let result = profile.normalized(limit: 3)
        #expect(result.terms == ["Jacobian", "énergie", "directional derivative"])
        #expect(result.discardedCount == 4)
        #expect(result.hasLongPhrases == false)
    }

    @Test func contextualStringsNeverExceedAppleLimit() {
        let profile = VocabularyProfile(id: "large", name: "Large", terms: (0..<120).map { "term\($0)" })
        let result = profile.normalized()
        #expect(result.terms.count == 100)
        #expect(result.discardedCount == 20)
    }

    @Test func builtInAcademicFixturesUseShortPhrases() {
        for profile in VocabularyProfile.builtIns {
            #expect(profile.normalized().terms.allSatisfy { $0.split(separator: " ").count <= 2 })
        }
    }
}
