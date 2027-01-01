import Foundation

struct TranscriptQualityDocument: Codable, Equatable, Sendable {
    static let currentVersion = 2
    let schema = "ultransc.transcript-quality"
    let version: Int
    let runID: String
    let jobID: String
    let totalWordCount: Int
    let uniqueWordCount: Int
    let lexicalDiversity: Double
    let repetitionWarning: Bool
    let dominantNGram: String?
    let dominantNGramSize: Int?
    let dominantNGramCount: Int
    let estimatedWordFraction: Double
    let maxIdenticalSegmentRun: Int
    let maxSimilarSegmentRun: Int
    let coverageEndMs: Int

    enum CodingKeys: String, CodingKey {
        case schema, version
        case runID = "run_id"
        case jobID = "job_id"
        case totalWordCount = "total_word_count"
        case uniqueWordCount = "unique_word_count"
        case lexicalDiversity = "lexical_diversity"
        case repetitionWarning = "repetition_warning"
        case dominantNGram = "dominant_ngram"
        case dominantNGramSize = "dominant_ngram_size"
        case dominantNGramCount = "dominant_ngram_count"
        case estimatedWordFraction = "estimated_word_fraction"
        case maxIdenticalSegmentRun = "max_identical_segment_run"
        case maxSimilarSegmentRun = "max_similar_segment_run"
        case coverageEndMs = "coverage_end_ms"
    }

    init(
        runID: String, jobID: String, totalWordCount: Int, uniqueWordCount: Int,
        lexicalDiversity: Double, repetitionWarning: Bool, dominantNGram: String?,
        dominantNGramSize: Int?, dominantNGramCount: Int, estimatedWordFraction: Double,
        maxIdenticalSegmentRun: Int, maxSimilarSegmentRun: Int, coverageEndMs: Int,
        version: Int = currentVersion
    ) {
        self.version = version; self.runID = runID; self.jobID = jobID
        self.totalWordCount = totalWordCount; self.uniqueWordCount = uniqueWordCount
        self.lexicalDiversity = lexicalDiversity; self.repetitionWarning = repetitionWarning
        self.dominantNGram = dominantNGram; self.dominantNGramSize = dominantNGramSize
        self.dominantNGramCount = dominantNGramCount
        self.estimatedWordFraction = estimatedWordFraction
        self.maxIdenticalSegmentRun = maxIdenticalSegmentRun
        self.maxSimilarSegmentRun = maxSimilarSegmentRun
        self.coverageEndMs = coverageEndMs
    }
}

enum TranscriptQualityAnalyzer {
    private struct Candidate {
        let phrase: String
        let size: Int
        let count: Int
        let fraction: Double
        let localBurstCount: Int
        let localBurstFraction: Double
    }

    static func analyze(runID: String, jobID: String, segments: [TranscriptSegment]) -> TranscriptQualityDocument {
        let normalizedSegments = segments.map { normalize($0.text) }
        let words = normalizedSegments.flatMap { $0.split(separator: " ").map(String.init) }
        let uniqueCount = Set(words).count
        let diversity = words.isEmpty ? 0 : Double(uniqueCount) / Double(words.count)
        let dominant = dominantCandidate(words: words)
        let identicalRun = longestAdjacentRun(normalizedSegments) { $0 == $1 && !$0.isEmpty }
        let similarRun = longestAdjacentRun(normalizedSegments) { similar($0, $1) }

        // A high absolute count is intentionally not enough. Topic phrases can
        // occur dozens of times across a long lecture without decoder collapse.
        // We require either substantial global coverage or a dense local burst.
        let repeatedPhraseWarning = dominant.map {
            ($0.count >= 20 && $0.fraction >= 0.10) ||
                ($0.localBurstCount >= 12 && $0.localBurstFraction >= 0.35)
        } ?? false
        let warning = repeatedPhraseWarning || identicalRun >= 8 || similarRun >= 12

        return TranscriptQualityDocument(
            runID: runID, jobID: jobID,
            totalWordCount: words.count, uniqueWordCount: uniqueCount,
            lexicalDiversity: diversity, repetitionWarning: warning,
            dominantNGram: dominant?.phrase, dominantNGramSize: dominant?.size,
            dominantNGramCount: dominant?.count ?? 0,
            estimatedWordFraction: dominant?.fraction ?? 0,
            maxIdenticalSegmentRun: identicalRun, maxSimilarSegmentRun: similarRun,
            coverageEndMs: segments.map(\.endMs).max() ?? 0
        )
    }

    static func normalize(_ text: String) -> String {
        let normalizedScalars = text.lowercased().unicodeScalars.map { scalar -> String in
            CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : " "
        }
        return normalizedScalars.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func dominantCandidate(words: [String]) -> Candidate? {
        guard words.count >= 3 else { return nil }
        var best: Candidate?
        for size in 3...min(8, words.count) {
            var positions: [String: [Int]] = [:]
            for index in 0...(words.count - size) {
                let phrase = words[index..<(index + size)].joined(separator: " ")
                positions[phrase, default: []].append(index)
            }
            for (phrase, indexes) in positions where indexes.count >= 3 {
                let selected = nonOverlappingIndexes(indexes, phraseSize: size)
                let fraction = min(1, Double(selected.count * size) / Double(words.count))
                let burst = strongestLocalBurst(selected, phraseSize: size, totalWords: words.count)
                let candidate = Candidate(
                    phrase: phrase, size: size, count: selected.count, fraction: fraction,
                    localBurstCount: burst.count, localBurstFraction: burst.fraction
                )
                if let current = best {
                    if candidate.fraction > current.fraction + 0.000_001 ||
                        (abs(candidate.fraction - current.fraction) <= 0.000_001 && candidate.size < current.size) ||
                        (candidate.fraction == current.fraction && candidate.size == current.size && candidate.count > current.count) {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
            }
        }
        return best
    }

    private static func nonOverlappingIndexes(_ indexes: [Int], phraseSize: Int) -> [Int] {
        var nextAllowed = 0
        var selected: [Int] = []
        for index in indexes where index >= nextAllowed {
            selected.append(index)
            nextAllowed = index + phraseSize
        }
        return selected
    }

    private static func strongestLocalBurst(
        _ indexes: [Int], phraseSize: Int, totalWords: Int, windowWords: Int = 300
    ) -> (count: Int, fraction: Double) {
        guard !indexes.isEmpty else { return (0, 0) }
        var end = 0
        var bestCount = 0
        var bestFraction = 0.0
        for start in indexes.indices {
            end = max(end, start)
            let windowEnd = indexes[start] + windowWords
            while end < indexes.count, indexes[end] < windowEnd { end += 1 }
            let count = end - start
            let availableWords = max(1, min(windowWords, totalWords - indexes[start]))
            let fraction = min(1, Double(count * phraseSize) / Double(availableWords))
            if fraction > bestFraction { bestCount = count; bestFraction = fraction }
        }
        return (bestCount, bestFraction)
    }

    private static func longestAdjacentRun(_ values: [String], predicate: (String, String) -> Bool) -> Int {
        guard !values.isEmpty else { return 0 }
        var maximum = 1
        var current = 1
        for index in 1..<values.count {
            if predicate(values[index - 1], values[index]) {
                current += 1
                maximum = max(maximum, current)
            } else {
                current = 1
            }
        }
        return maximum
    }

    private static func similar(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        let left = Set(lhs.split(separator: " "))
        let right = Set(rhs.split(separator: " "))
        guard min(left.count, right.count) >= 3 else { return false }
        let lengthRatio = Double(min(lhs.count, rhs.count)) / Double(max(lhs.count, rhs.count))
        guard lengthRatio >= 0.8 else { return false }
        let union = left.union(right).count
        let jaccard = union == 0 ? 0 : Double(left.intersection(right).count) / Double(union)
        return jaccard >= 0.85
    }
}
