import Foundation

enum IntakeStage: String, Codable, CaseIterable, Sendable {
    case queued, copying, hashing, deduplicating, inspecting
    case creatingJob = "creating_job"
    case ready, failed, interrupted

    var isTransitional: Bool { ![.ready, .failed, .interrupted].contains(self) }
}

struct IntakeRecord: Codable, Equatable, Identifiable, Sendable {
    let schema: String
    let version: Int
    let importID: String
    let mechanism: String
    let createdAt: String
    var stage: IntakeStage
    var stageChangedAt: String
    let originalFilename: String
    var temporaryFilename: String?
    var temporaryBytes: Int?
    var temporaryExists: Bool?
    var targetPath: String?
    var error: String?
    var retryCount: Int

    var id: String { importID }

    init(importID: String, mechanism: String, originalFilename: String, now: Date = Date()) {
        schema = "ultransc.intake"
        version = 1
        self.importID = importID
        self.mechanism = mechanism
        createdAt = RFC3339.string(from: now)
        stage = .queued
        stageChangedAt = createdAt
        self.originalFilename = originalFilename
        temporaryFilename = nil
        temporaryBytes = nil
        temporaryExists = nil
        targetPath = nil
        error = nil
        retryCount = 0
    }

    mutating func transition(to stage: IntakeStage, error: String? = nil, now: Date = Date()) {
        self.stage = stage
        stageChangedAt = RFC3339.string(from: now)
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case schema, version, mechanism, stage, error
        case importID = "import_id"
        case createdAt = "created_at"
        case stageChangedAt = "stage_changed_at"
        case originalFilename = "original_filename"
        case temporaryFilename = "temporary_filename"
        case temporaryBytes = "temporary_bytes"
        case temporaryExists = "temporary_exists"
        case targetPath = "target_path"
        case retryCount = "retry_count"
    }
}

enum ImportBatch {
    /// Runs every item even when some fail, and returns the failures in order.
    static func run<Item: Sendable>(
        _ items: [Item], isolation: isolated (any Actor)? = #isolation,
        operation: (Item) async throws -> Void
    ) async -> [(item: Item, error: any Error)] {
        var failures: [(item: Item, error: any Error)] = []
        for item in items {
            do { try await operation(item) }
            catch { failures.append((item, error)) }
        }
        return failures
    }
}

struct PendingImportDescriptor: Codable, Equatable, Identifiable, Sendable {
    let schema: String
    let version: Int
    let importID: String
    let createdAt: String
    let filename: String
    let originalFilename: String
    let contextID: String?

    var id: String { importID }

    init(importID: String, createdAt: String, filename: String, originalFilename: String, contextID: String? = nil) {
        schema = "ultransc.pending-import"
        version = 1
        self.importID = importID
        self.createdAt = createdAt
        self.filename = filename
        self.originalFilename = originalFilename
        self.contextID = contextID
    }

    enum CodingKeys: String, CodingKey {
        case schema, version, filename
        case importID = "import_id"
        case createdAt = "created_at"
        case originalFilename = "original_filename"
        case contextID = "context_id"
    }
}
