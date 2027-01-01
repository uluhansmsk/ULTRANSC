import Foundation

private struct ContractCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private func rejectUnknownFields(_ decoder: Decoder, allowed: Set<String>, context: String) throws {
    let container = try decoder.container(keyedBy: ContractCodingKey.self)
    let unknown = container.allKeys.map(\.stringValue).filter { !allowed.contains($0) }.sorted()
    guard unknown.isEmpty else {
        throw DecodingError.dataCorrupted(.init(
            codingPath: decoder.codingPath,
            debugDescription: "\(context) has unsupported field(s): \(unknown.joined(separator: ", "))"
        ))
    }
}

enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case integer(Int)
    case number(Double)
    case boolean(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .boolean(value) }
        else if let value = try? container.decode(Int.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value") }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value):
            guard value.isFinite else { throw EncodingError.invalidValue(value, .init(codingPath: [], debugDescription: "Non-finite JSON number")) }
            try container.encode(value)
        case .boolean(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

struct SourceDescription: Codable, Equatable, Sendable {
    let origin: String
    let file: String
    let originalFilename: String?
    let bytes: Int?
    let sha256: String?
    let recordedAt: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case origin, file, bytes, sha256
        case originalFilename = "original_filename"
        case recordedAt = "recorded_at"
    }

    init(
        origin: String, file: String, originalFilename: String?,
        bytes: Int?, sha256: String?, recordedAt: String?
    ) {
        self.origin = origin; self.file = file; self.originalFilename = originalFilename
        self.bytes = bytes; self.sha256 = sha256; self.recordedAt = recordedAt
    }

    init(from decoder: Decoder) throws {
        try rejectUnknownFields(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)), context: "source")
        let values = try decoder.container(keyedBy: CodingKeys.self)
        origin = try values.decode(String.self, forKey: .origin)
        file = try values.decode(String.self, forKey: .file)
        originalFilename = try values.decodeIfPresent(String.self, forKey: .originalFilename)
        bytes = try values.decodeIfPresent(Int.self, forKey: .bytes)
        sha256 = try values.decodeIfPresent(String.self, forKey: .sha256)
        recordedAt = try values.decodeIfPresent(String.self, forKey: .recordedAt)
    }
}

struct TranscriptionJob: Codable, Equatable, Sendable {
    let schema: String
    let version: Int
    let jobID: String
    let createdAt: String
    let language: String
    let engine: String
    let source: SourceDescription
    let metadata: [String: JSONValue]?
    let vocabulary: [String]?

    init(
        jobID: String,
        createdAt: String,
        language: String,
        engine: String = "apple-speech",
        source: SourceDescription,
        metadata: [String: JSONValue]? = nil,
        vocabulary: [String]? = nil
    ) {
        schema = "ultransc.job"
        version = 1
        self.jobID = jobID
        self.createdAt = createdAt
        self.language = language
        self.engine = engine
        self.source = source
        self.metadata = metadata?.isEmpty == true ? nil : metadata
        self.vocabulary = vocabulary?.isEmpty == true ? nil : vocabulary
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case schema, version, language, engine, source, metadata, vocabulary
        case jobID = "job_id"
        case createdAt = "created_at"
    }


    init(from decoder: Decoder) throws {
        try rejectUnknownFields(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)), context: "job")
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decode(String.self, forKey: .schema)
        version = try values.decode(Int.self, forKey: .version)
        jobID = try values.decode(String.self, forKey: .jobID)
        createdAt = try values.decode(String.self, forKey: .createdAt)
        language = try values.decode(String.self, forKey: .language)
        engine = try values.decode(String.self, forKey: .engine)
        source = try values.decode(SourceDescription.self, forKey: .source)
        metadata = try values.decodeIfPresent([String: JSONValue].self, forKey: .metadata)
        vocabulary = try values.decodeIfPresent([String].self, forKey: .vocabulary)
    }
}

struct TranscriptSegment: Codable, Equatable, Sendable {
    let index: Int
    let startMs: Int
    let endMs: Int
    let text: String
    let confidence: Double?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case index, text, confidence
        case startMs = "start_ms"
        case endMs = "end_ms"
    }

    init(index: Int, startMs: Int, endMs: Int, text: String, confidence: Double?) {
        self.index = index; self.startMs = startMs; self.endMs = endMs
        self.text = text; self.confidence = confidence
    }


    init(from decoder: Decoder) throws {
        try rejectUnknownFields(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)), context: "segment")
        let values = try decoder.container(keyedBy: CodingKeys.self)
        index = try values.decode(Int.self, forKey: .index)
        startMs = try values.decode(Int.self, forKey: .startMs)
        endMs = try values.decode(Int.self, forKey: .endMs)
        text = try values.decode(String.self, forKey: .text)
        confidence = try values.decodeIfPresent(Double.self, forKey: .confidence)
    }
}

struct EngineIdentity: Codable, Equatable, Sendable {
    let id: String
    let version: String?

    private enum CodingKeys: String, CodingKey, CaseIterable { case id, version }

    init(id: String, version: String?) { self.id = id; self.version = version }

    init(from decoder: Decoder) throws {
        try rejectUnknownFields(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)), context: "engine")
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        version = try values.decodeIfPresent(String.self, forKey: .version)
    }
}

struct ResultSource: Codable, Equatable, Sendable {
    let file: String
    let durationMs: Int
    let bytes: Int?
    let sha256: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case file, bytes, sha256
        case durationMs = "duration_ms"
    }


    init(file: String, durationMs: Int, bytes: Int?, sha256: String?) {
        self.file = file; self.durationMs = durationMs; self.bytes = bytes; self.sha256 = sha256
    }

    init(from decoder: Decoder) throws {
        try rejectUnknownFields(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)), context: "result source")
        let values = try decoder.container(keyedBy: CodingKeys.self)
        file = try values.decode(String.self, forKey: .file)
        durationMs = try values.decode(Int.self, forKey: .durationMs)
        bytes = try values.decodeIfPresent(Int.self, forKey: .bytes)
        sha256 = try values.decodeIfPresent(String.self, forKey: .sha256)
    }
}

struct ProcessingMetrics: Codable, Equatable, Sendable {
    let startedAt: String
    let completedAt: String
    let processingMs: Int

    enum CodingKeys: String, CodingKey, CaseIterable {
        case startedAt = "started_at"
        case completedAt = "completed_at"
        case processingMs = "processing_ms"
    }


    init(startedAt: String, completedAt: String, processingMs: Int) {
        self.startedAt = startedAt; self.completedAt = completedAt; self.processingMs = processingMs
    }

    init(from decoder: Decoder) throws {
        try rejectUnknownFields(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)), context: "metrics")
        let values = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try values.decode(String.self, forKey: .startedAt)
        completedAt = try values.decode(String.self, forKey: .completedAt)
        processingMs = try values.decode(Int.self, forKey: .processingMs)
    }
}

struct TranscriptionResult: Codable, Equatable, Sendable {
    let schema: String
    let version: Int
    let jobID: String
    let status: String
    let language: String
    let engine: EngineIdentity
    let source: ResultSource
    let segments: [TranscriptSegment]
    let metrics: ProcessingMetrics

    init(
        jobID: String,
        language: String,
        engine: EngineIdentity,
        source: ResultSource,
        segments: [TranscriptSegment],
        metrics: ProcessingMetrics
    ) {
        schema = "ultransc.result"
        version = 1
        self.jobID = jobID
        status = "completed"
        self.language = language
        self.engine = engine
        self.source = source
        self.segments = segments
        self.metrics = metrics
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case schema, version, status, language, engine, source, segments, metrics
        case jobID = "job_id"
    }


    init(from decoder: Decoder) throws {
        try rejectUnknownFields(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)), context: "result")
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decode(String.self, forKey: .schema)
        version = try values.decode(Int.self, forKey: .version)
        jobID = try values.decode(String.self, forKey: .jobID)
        status = try values.decode(String.self, forKey: .status)
        language = try values.decode(String.self, forKey: .language)
        engine = try values.decode(EngineIdentity.self, forKey: .engine)
        source = try values.decode(ResultSource.self, forKey: .source)
        segments = try values.decode([TranscriptSegment].self, forKey: .segments)
        metrics = try values.decode(ProcessingMetrics.self, forKey: .metrics)
    }
}
