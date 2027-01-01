import Foundation

enum ULTRANSCContractError: LocalizedError, Equatable {
    case invalid(String)

    var errorDescription: String? {
        switch self { case .invalid(let message): message }
    }
}

enum ContractValidation {
    private static let tokenPattern = #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#
    private static let languagePattern = #"^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8})*$"#
    private static let shaPattern = #"^[0-9a-f]{64}$"#
    private static let trimSet = CharacterSet(charactersIn: " \t\n\u{000C}\u{000B}")

    static func validate(_ job: TranscriptionJob) throws {
        guard job.schema == "ultransc.job", job.version == 1 else { throw invalid("Unsupported job schema or version") }
        try validateUUIDv7(job.jobID)
        guard RFC3339.date(from: job.createdAt) != nil else { throw invalid("created_at must be RFC 3339 with an offset") }
        guard matches(job.language, languagePattern) else { throw invalid("Invalid language tag") }
        guard matches(job.engine, tokenPattern) else { throw invalid("Invalid requested engine") }
        try validate(job.source)
        if let metadata = job.metadata { try validateJSON(metadata) }
        if let vocabulary = job.vocabulary {
            guard vocabulary.allSatisfy({ !$0.trimmingCharacters(in: trimSet).isEmpty }) else {
                throw invalid("Vocabulary entries must not be empty")
            }
        }
    }

    static func validate(_ result: TranscriptionResult) throws {
        guard result.schema == "ultransc.result", result.version == 1 else { throw invalid("Unsupported result schema or version") }
        try validateUUIDv7(result.jobID)
        guard result.status == "completed" else { throw invalid("Result V1 status must be completed") }
        guard matches(result.language, languagePattern) else { throw invalid("Invalid language tag") }
        guard matches(result.engine.id, tokenPattern) else { throw invalid("Invalid engine identifier") }
        if let version = result.engine.version, version.trimmingCharacters(in: trimSet).isEmpty {
            throw invalid("Engine version must not be empty")
        }
        try validateSafeFile(result.source.file, field: "source.file")
        guard result.source.durationMs >= 0 else { throw invalid("Source duration must be non-negative") }
        if let bytes = result.source.bytes, bytes < 0 { throw invalid("Source bytes must be non-negative") }
        if let hash = result.source.sha256, !matches(hash, shaPattern) { throw invalid("Invalid SHA-256") }
        guard RFC3339.date(from: result.metrics.startedAt) != nil,
              RFC3339.date(from: result.metrics.completedAt) != nil,
              result.metrics.processingMs >= 0 else { throw invalid("Invalid processing metrics") }
        guard let start = RFC3339.date(from: result.metrics.startedAt),
              let end = RFC3339.date(from: result.metrics.completedAt), end >= start else {
            throw invalid("completed_at precedes started_at")
        }
        var previousEnd = 0
        for (expectedIndex, segment) in result.segments.enumerated() {
            guard segment.index == expectedIndex else { throw invalid("Segment indexes must be contiguous from zero") }
            guard segment.startMs >= 0, segment.endMs >= segment.startMs else { throw invalid("Invalid segment range") }
            guard expectedIndex == 0 || segment.startMs >= previousEnd else { throw invalid("Segments overlap") }
            guard segment.endMs <= result.source.durationMs else { throw invalid("Segment exceeds source duration") }
            let normalized = normalizeText(segment.text)
            guard normalized.isEmpty == false else { throw invalid("Segment text is empty") }
            guard normalized == segment.text else { throw invalid("Segment text is not normalized") }
            if let confidence = segment.confidence, !(0 ... 1).contains(confidence) { throw invalid("Invalid confidence") }
            previousEnd = segment.endMs
        }
    }

    static func normalizeText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: trimSet)
    }

    static func validateUUIDv7(_ value: String) throws {
        guard value == value.lowercased(), UUID(uuidString: value) != nil,
              value.count == 36, value[value.index(value.startIndex, offsetBy: 14)] == "7",
              "89ab".contains(value[value.index(value.startIndex, offsetBy: 19)]) else {
            throw invalid("job_id must be a canonical lowercase UUIDv7")
        }
    }

    private static func validate(_ source: SourceDescription) throws {
        guard matches(source.origin, tokenPattern) else { throw invalid("Invalid source origin") }
        try validateSafeFile(source.file, field: "source.file")
        if let original = source.originalFilename { try validateSafeFile(original, field: "source.original_filename") }
        if let bytes = source.bytes, bytes < 0 { throw invalid("Source bytes must be non-negative") }
        if let hash = source.sha256, !matches(hash, shaPattern) { throw invalid("Invalid SHA-256") }
        if let recordedAt = source.recordedAt, RFC3339.date(from: recordedAt) == nil { throw invalid("Invalid recorded_at") }
    }

    private static func validateSafeFile(_ value: String, field: String) throws {
        guard !value.isEmpty, value != ".", value != "..",
              !value.contains("/"), !value.contains("\\"), !value.contains("\0") else {
            throw invalid("\(field) must be one safe relative file name")
        }
    }

    private static func validateJSON(_ object: [String: JSONValue]) throws {
        for value in object.values { try validateJSON(value) }
    }

    private static func validateJSON(_ value: JSONValue) throws {
        switch value {
        case .number(let number) where !number.isFinite:
            throw invalid("Metadata numbers must be finite")
        case .object(let object):
            try validateJSON(object)
        case .array(let array):
            for item in array { try validateJSON(item) }
        default:
            break
        }
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    private static func invalid(_ message: String) -> ULTRANSCContractError { .invalid(message) }
}

enum RFC3339 {
    private static func formatter(fractional: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter
    }

    static func string(from date: Date) -> String { formatter(fractional: false).string(from: date) }

    static func date(from value: String) -> Date? {
        guard value.contains("T"), value.hasSuffix("Z") || value.dropFirst(10).contains("+") || value.dropFirst(10).contains("-") else { return nil }
        return formatter(fractional: false).date(from: value) ?? formatter(fractional: true).date(from: value)
    }
}
