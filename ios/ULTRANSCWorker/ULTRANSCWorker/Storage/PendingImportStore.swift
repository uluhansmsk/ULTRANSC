import Foundation

actor PendingImportStore {
    private let fileManager: FileManager
    private let groupRootOverride: URL?

    init(groupRoot: URL? = nil, fileManager: FileManager = .default) {
        groupRootOverride = groupRoot
        self.fileManager = fileManager
    }

    func pending() throws -> [(PendingImportDescriptor, URL)] {
        let root = try pendingRoot()
        let directories = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return directories.compactMap { directory in
            guard let data = try? Data(contentsOf: directory.appending(path: "pending.json")),
                  let descriptor = try? JSONDecoder().decode(PendingImportDescriptor.self, from: data),
                  isSafeComponent(descriptor.importID), isSafeComponent(descriptor.filename) else { return nil }
            let audio = directory.appending(path: descriptor.filename)
            guard fileManager.fileExists(atPath: audio.path) else { return nil }
            return (descriptor, audio)
        }.sorted { $0.0.createdAt < $1.0.createdAt }
    }

    func remove(_ descriptor: PendingImportDescriptor) throws {
        guard isSafeComponent(descriptor.importID) else {
            throw ULTRANSCContractError.invalid("Invalid pending import identity")
        }
        let directory = try pendingRoot().appending(path: descriptor.importID, directoryHint: .isDirectory)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.removeItem(at: directory)
    }

    func count() throws -> Int { try pending().count }

    private func isSafeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." &&
            !value.contains("/") && !value.contains("\\") && !value.contains("\0")
    }

    private func pendingRoot() throws -> URL {
        let groupRoot: URL
        if let groupRootOverride { groupRoot = groupRootOverride }
        else {
            guard let value = fileManager.containerURL(forSecurityApplicationGroupIdentifier: SharedContainer.groupIdentifier) else {
                throw WorkerError.exportFailed("The ULTRANSC shared container is unavailable")
            }
            groupRoot = value
        }
        let root = groupRoot.appending(path: "PendingImports", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
