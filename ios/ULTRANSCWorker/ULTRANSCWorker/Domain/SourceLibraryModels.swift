import Foundation

struct ImportedSource: Sendable, Equatable {
    let job: TranscriptionJob
    let localURL: URL
    let originalFilename: String
    let byteCount: Int
    let sha256: String
    let durationMs: Int

    var jobID: String { job.jobID }
    var bundleFilename: String { job.source.file }
}

enum ManagedSourceOrigin: String, Codable, CaseIterable, Sendable {
    case ipadRecorder = "ipad_recorder"
    case ipadFiles = "ipad_files"
    case ipadShare = "ipad_share"
    case openURL = "ipad_open"
    case legacyImport = "legacy_import"
    case legacyBundle = "legacy_bundle"

    var title: String {
        switch self {
        case .ipadRecorder: "Recorded"
        case .ipadFiles: "Files"
        case .ipadShare: "Shared"
        case .openURL: "Opened"
        case .legacyImport: "Legacy Import"
        case .legacyBundle: "Legacy Bundle"
        }
    }
}

enum LegacyItemKind: String, Codable, Sendable { case legacyImport = "legacy_import", legacyBundle = "legacy_bundle" }

struct LegacyLibraryItem: Identifiable, Equatable, Sendable {
    let id: String
    let kind: LegacyItemKind
    let title: String
    let directoryURL: URL
    let audioURL: URL?
    let resultURL: URL?
    let createdAt: Date?
    let canonicalResultIsValid: Bool
    let adoptionID: String?
}

struct StorageRootDiagnostic: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let isCurrent: Bool
    let jobs: Int
    let legacyImports: Int
    let legacyBundles: Int
    let activeRecordings: Int
}

struct StorageDiagnostics: Equatable, Sendable {
    let roots: [StorageRootDiagnostic]
    let pendingImports: Int
    var currentJobs: Int { roots.reduce(0) { $0 + $1.jobs } }
    var legacyImports: Int { roots.reduce(0) { $0 + $1.legacyImports } }
    var legacyBundles: Int { roots.reduce(0) { $0 + $1.legacyBundles } }
    var activeRecordings: Int { roots.reduce(0) { $0 + $1.activeRecordings } }
}

struct LibraryIndexReport: Equatable, Sendable {
    let sources: Int
    let legacyItems: Int
    let malformedEntries: Int
    let orphanEntries: Int
}

struct ManagedSourceMetadata: Codable, Equatable, Sendable {
    let schema: String
    let version: Int
    let jobID: String
    var title: String
    var course: String?
    var lecture: String?
    var professor: String?
    var notes: String?
    var contextID: String?
    var vocabularyProfileID: String?
    let origin: String
    let createdAt: String
    var updatedAt: String
    let durationMs: Int
    let audioBytes: Int

    init(
        jobID: String, title: String, origin: String, createdAt: String,
        durationMs: Int, audioBytes: Int, course: String? = nil,
        lecture: String? = nil, professor: String? = nil, notes: String? = nil,
        contextID: String? = nil, vocabularyProfileID: String? = nil
    ) {
        schema = "ultransc.source"
        version = 1
        self.jobID = jobID
        self.title = title
        self.origin = origin
        self.createdAt = createdAt
        updatedAt = createdAt
        self.durationMs = durationMs
        self.audioBytes = audioBytes
        self.course = course
        self.lecture = lecture
        self.professor = professor
        self.notes = notes
        self.contextID = contextID
        self.vocabularyProfileID = vocabularyProfileID
    }

    enum CodingKeys: String, CodingKey {
        case schema, version, title, course, lecture, professor, notes, origin
        case jobID = "job_id"
        case contextID = "context_id"
        case vocabularyProfileID = "vocabulary_profile_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case durationMs = "duration_ms"
        case audioBytes = "audio_bytes"
    }
}

struct LibraryRunSummary: Codable, Equatable, Sendable {
    let runID: String
    let mode: String
    let status: RunStatus
    let startedAt: String
    let processingMs: Int
    let presetID: String?
    let resultAvailable: Bool

    enum CodingKeys: String, CodingKey {
        case mode, status
        case runID = "run_id"
        case startedAt = "started_at"
        case processingMs = "processing_ms"
        case presetID = "preset_id"
        case resultAvailable = "result_available"
    }
}

struct LibraryItem: Identifiable, Equatable, Sendable {
    var id: String { jobID }
    let jobID: String
    var metadata: ManagedSourceMetadata
    let sourceFilename: String
    let sha256: String?
    let runCount: Int
    let latestRun: LibraryRunSummary?
    let hasCompletedRun: Bool
    let generatedBytes: Int

    var isTranscribed: Bool { hasCompletedRun }
    var lifecycleState: SourceLifecycleState {
        guard let latestRun else { return .ready }
        switch latestRun.status {
        case .completed: return latestRun.resultAvailable ? .completed : .failed
        case .failed, .cancelled: return .failed
        }
    }
}

enum SourceLifecycleState: String, Codable, Sendable { case importing, ready, transcribing, completed, failed }

struct SavedContext: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var language: String
    var preferredMode: TranscriptionMode
    var vocabularyProfileID: String
    var professor: String?
    var titlePrefix: String?
}

enum LibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case all, recorded, imported, transcribed, needsAttention = "needs_attention"
    var id: String { rawValue }
    var title: String { self == .needsAttention ? "Needs Attention" : rawValue.capitalized }
}
