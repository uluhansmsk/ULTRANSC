import Foundation

enum SharedContainer {
    static let groupIdentifier = "group.com.ultransc.worker"
}

struct AppPaths: Sendable {
    let root: URL

    init(root: URL? = nil, fileManager: FileManager = .default) throws {
        if let root { self.root = root }
        else {
            guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                throw WorkerError.exportFailed("Application Support is unavailable")
            }
            self.root = base.appending(path: "ULTRANSC", directoryHint: .isDirectory)
        }
        try fileManager.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    var jobs: URL { root.appending(path: "Jobs", directoryHint: .isDirectory) }
    var activeRecordings: URL { root.appending(path: "ActiveRecordings", directoryHint: .isDirectory) }
    var settings: URL { root.appending(path: "Settings", directoryHint: .isDirectory) }
    var legacyImports: URL { root.appending(path: "Imports", directoryHint: .isDirectory) }
    var legacyBundles: URL { root.appending(path: "Bundles", directoryHint: .isDirectory) }
    var whisperModels: URL { root.appending(path: "WhisperModels", directoryHint: .isDirectory) }

    func discoveredRoots(fileManager: FileManager = .default) -> [URL] {
        var candidates = [root]
        let applicationSupport = root.deletingLastPathComponent()
        candidates.append(applicationSupport)
        if let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            candidates.append(documents.appending(path: "ULTRANSC", directoryHint: .isDirectory))
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }
}

enum JSONFile {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0a)
        return data
    }
}
