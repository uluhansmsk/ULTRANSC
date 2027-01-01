import Foundation

struct VocabularyProfile: Codable, Equatable, Identifiable, Sendable {
    static let maximumContextualStrings = 100

    let id: String
    let name: String
    let terms: [String]

    struct Normalized: Equatable, Sendable {
        let terms: [String]
        let discardedCount: Int
        let hasLongPhrases: Bool
    }

    func normalized(limit: Int = maximumContextualStrings) -> Normalized {
        var seen: Set<String> = []
        var output: [String] = []
        var discarded = 0
        var hasLongPhrases = false
        for raw in terms {
            let term = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard !term.isEmpty else { discarded += 1; continue }
            let key = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            guard seen.insert(key).inserted else { discarded += 1; continue }
            guard output.count < max(0, limit) else { discarded += 1; continue }
            if term.split(separator: " ").count > 2 { hasLongPhrases = true }
            output.append(term)
        }
        return Normalized(terms: output, discardedCount: discarded, hasLongPhrases: hasLongPhrases)
    }

    static let general = VocabularyProfile(id: "general", name: "General", terms: [])
    static let mathematicalAnalysis = VocabularyProfile(
        id: "mathematical-analysis", name: "Mathematical Analysis",
        terms: ["Euclidean", "Euclidean space", "vector", "scalar", "basis", "canonical basis", "linear combination", "linear independence", "dimension", "inner product", "dot product", "norm", "Euclidean norm", "unit vector", "orthogonal", "parallel", "Cartesian", "coordinate", "gradient", "Jacobian", "Hessian", "directional derivative", "cross product", "triangle inequality"]
    )
    static let physics = VocabularyProfile(
        id: "physics-electromagnetism", name: "Physics / Electromagnetism",
        terms: ["Coulomb", "Coulomb law", "electrostatic", "permittivity", "epsilon", "electric field", "electric potential", "potential energy", "kinetic energy", "superposition", "unit vector", "Cartesian", "electron", "point charge", "capacitance", "Kirchhoff", "Tellegen"]
    )
    static let algorithms = VocabularyProfile(
        id: "algorithms", name: "Algorithms",
        terms: ["pointer", "heap allocation", "asymptotic complexity", "data structure", "binary tree", "hash table", "linked list", "recursion", "Big O"]
    )
    static let builtIns = [general, mathematicalAnalysis, physics, algorithms]
}
