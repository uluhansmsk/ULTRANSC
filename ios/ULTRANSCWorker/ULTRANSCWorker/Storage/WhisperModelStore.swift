import CryptoKit
import Foundation

actor WhisperModelStore {
    private struct FileFingerprint: Equatable {
        let bytes: Int64
        let modificationDate: Date?
    }

    private let fileManager: FileManager
    private let root: URL
    private var activeModelUses: [WhisperModelID: Int] = [:]
    private var activeVADUses = 0
    private var verifiedModels: [WhisperModelID: FileFingerprint] = [:]
    private var verifiedVAD: FileFingerprint?

    init(root: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        self.root = try root ?? AppPaths(fileManager: fileManager).whisperModels
        try fileManager.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    func status(for model: WhisperModel) -> WhisperModelStatus {
        let url = modelURL(for: model)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return WhisperModelStatus(
            model: model,
            installed: fileManager.fileExists(atPath: url.path) && Int64(values?.fileSize ?? 0) == model.expectedBytes,
            coreMLEncoderInstalled: fileManager.fileExists(atPath: coreMLURL(for: model).path),
            actualBytes: values?.fileSize.map(Int64.init)
        )
    }

    func statuses() -> [WhisperModelStatus] { WhisperModel.supported.map(status(for:)) }

    func modelLocation(for id: WhisperModelID) -> URL {
        modelURL(for: WhisperModel.specification(for: id))
    }

    func installedModelURL(for id: WhisperModelID) throws -> URL {
        let model = WhisperModel.specification(for: id)
        let state = status(for: model)
        guard state.installed else {
            throw ULTRANSCContractError.invalid("\(model.displayName) is not installed. Import the verified model in Settings > Diagnostics > Engine Lab.")
        }
        return modelURL(for: model)
    }

    func preflight(for id: WhisperModelID) throws -> WhisperModelPreflight {
        let model = WhisperModel.specification(for: id)
        let url = modelURL(for: model)
        let exists = fileManager.fileExists(atPath: url.path)
        guard exists else {
            return WhisperModelPreflight(
                model: model, url: url, exists: false, isRegularFile: false,
                actualBytes: nil, hashStatus: .notChecked
            )
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        let bytes = values.fileSize.map(Int64.init)
        let isRegular = values.isRegularFile == true
        guard isRegular, bytes == model.expectedBytes else {
            return WhisperModelPreflight(
                model: model, url: url, exists: true, isRegularFile: isRegular,
                actualBytes: bytes, hashStatus: .notChecked
            )
        }
        return WhisperModelPreflight(
            model: model, url: url, exists: true, isRegularFile: true,
            actualBytes: bytes, hashStatus: .notChecked
        )
    }

    func verifyHash(_ preflight: WhisperModelPreflight) throws -> WhisperModelPreflight {
        guard preflight.exists, preflight.isRegularFile,
              preflight.actualBytes == preflight.model.expectedBytes else { return preflight }
        let current = try fingerprint(preflight.url)
        if current.modificationDate != nil, verifiedModels[preflight.model.id] == current {
            return WhisperModelPreflight(
                model: preflight.model, url: preflight.url, exists: true, isRegularFile: true,
                actualBytes: preflight.actualBytes, hashStatus: .verified
            )
        }
        let digest = try sha256(of: preflight.url)
        if digest == preflight.model.sha256, current.modificationDate != nil {
            verifiedModels[preflight.model.id] = current
        }
        else { verifiedModels.removeValue(forKey: preflight.model.id) }
        return WhisperModelPreflight(
            model: preflight.model, url: preflight.url, exists: true, isRegularFile: true,
            actualBytes: preflight.actualBytes,
            hashStatus: digest == preflight.model.sha256 ? .verified : .mismatch
        )
    }

    func install(model id: WhisperModelID, from externalURL: URL) throws {
        try requireMutable(model: id)
        let model = WhisperModel.specification(for: id)
        let scoped = externalURL.startAccessingSecurityScopedResource()
        defer { if scoped { externalURL.stopAccessingSecurityScopedResource() } }
        try requireImportCapacity(bytes: model.expectedBytes)
        let temporary = root.appending(path: ".\(UUID().uuidString)-\(model.filename)")
        defer { try? fileManager.removeItem(at: temporary) }
        try fileManager.copyItem(at: externalURL, to: temporary)
        let values = try temporary.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, Int64(values.fileSize ?? 0) == model.expectedBytes else {
            throw ULTRANSCContractError.invalid("The selected file does not match the expected \(model.displayName) size.")
        }
        let digest = try sha256(of: temporary)
        guard digest == model.sha256 else {
            throw ULTRANSCContractError.invalid("The selected model failed SHA-256 verification and was not installed.")
        }
        let destination = modelURL(for: model)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
        let installedFingerprint = try fingerprint(destination)
        if installedFingerprint.modificationDate != nil { verifiedModels[id] = installedFingerprint }
    }

    func remove(_ id: WhisperModelID) throws {
        try requireMutable(model: id)
        let model = WhisperModel.specification(for: id)
        let url = modelURL(for: model)
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
        verifiedModels.removeValue(forKey: id)
    }

    func hasCoreMLEncoder(for id: WhisperModelID) -> Bool {
        fileManager.fileExists(atPath: coreMLURL(for: WhisperModel.specification(for: id)).path)
    }

    func vadStatus() -> WhisperVADModelStatus {
        let model = WhisperVADModel.sileroV620
        let url = vadModelURL(for: model)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return WhisperVADModelStatus(
            model: model,
            installed: fileManager.fileExists(atPath: url.path) && Int64(values?.fileSize ?? 0) == model.expectedBytes,
            actualBytes: values?.fileSize.map(Int64.init)
        )
    }

    func vadModelLocation() -> URL { vadModelURL(for: .sileroV620) }

    func vadPreflight() throws -> WhisperVADModelPreflight {
        let model = WhisperVADModel.sileroV620
        let url = vadModelURL(for: model)
        let exists = fileManager.fileExists(atPath: url.path)
        guard exists else {
            return WhisperVADModelPreflight(
                model: model, url: url, exists: false, isRegularFile: false,
                actualBytes: nil, hashStatus: .notChecked
            )
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        return WhisperVADModelPreflight(
            model: model, url: url, exists: true, isRegularFile: values.isRegularFile == true,
            actualBytes: values.fileSize.map(Int64.init), hashStatus: .notChecked
        )
    }

    func verifyVADHash(_ preflight: WhisperVADModelPreflight) throws -> WhisperVADModelPreflight {
        guard preflight.exists, preflight.isRegularFile,
              preflight.actualBytes == preflight.model.expectedBytes else { return preflight }
        let current = try fingerprint(preflight.url)
        if current.modificationDate != nil, verifiedVAD == current {
            return WhisperVADModelPreflight(
                model: preflight.model, url: preflight.url, exists: true, isRegularFile: true,
                actualBytes: preflight.actualBytes, hashStatus: .verified
            )
        }
        let digest = try sha256(of: preflight.url)
        verifiedVAD = digest == preflight.model.sha256 && current.modificationDate != nil ? current : nil
        return WhisperVADModelPreflight(
            model: preflight.model, url: preflight.url, exists: true, isRegularFile: true,
            actualBytes: preflight.actualBytes,
            hashStatus: digest == preflight.model.sha256 ? .verified : .mismatch
        )
    }

    func installVADModel(from externalURL: URL) throws {
        try requireVADMutable()
        let model = WhisperVADModel.sileroV620
        let scoped = externalURL.startAccessingSecurityScopedResource()
        defer { if scoped { externalURL.stopAccessingSecurityScopedResource() } }
        try requireImportCapacity(bytes: model.expectedBytes)
        let temporary = root.appending(path: ".\(UUID().uuidString)-\(model.filename)")
        defer { try? fileManager.removeItem(at: temporary) }
        try fileManager.copyItem(at: externalURL, to: temporary)
        let values = try temporary.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, Int64(values.fileSize ?? 0) == model.expectedBytes else {
            throw ULTRANSCContractError.invalid("The selected file does not match the expected Whisper VAD model size.")
        }
        guard try sha256(of: temporary) == model.sha256 else {
            throw ULTRANSCContractError.invalid("The selected VAD model failed SHA-256 verification and was not installed.")
        }
        let destination = vadModelURL(for: model)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
        let installedFingerprint = try fingerprint(destination)
        verifiedVAD = installedFingerprint.modificationDate == nil ? nil : installedFingerprint
    }

    func removeVADModel() throws {
        try requireVADMutable()
        let url = vadModelURL(for: .sileroV620)
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
        verifiedVAD = nil
    }

    private func modelURL(for model: WhisperModel) -> URL { root.appending(path: model.filename) }
    private func vadModelURL(for model: WhisperVADModel) -> URL { root.appending(path: model.filename) }
    private func coreMLURL(for model: WhisperModel) -> URL { root.appending(path: model.coreMLEncoderDirectoryName, directoryHint: .isDirectory) }

    func beginUsage(model id: WhisperModelID, includesVAD: Bool) {
        activeModelUses[id, default: 0] += 1
        if includesVAD { activeVADUses += 1 }
    }

    func endUsage(model id: WhisperModelID, includesVAD: Bool) {
        let remaining = max(0, activeModelUses[id, default: 0] - 1)
        if remaining == 0 { activeModelUses.removeValue(forKey: id) }
        else { activeModelUses[id] = remaining }
        if includesVAD { activeVADUses = max(0, activeVADUses - 1) }
    }

    private func requireMutable(model id: WhisperModelID) throws {
        guard activeModelUses[id, default: 0] == 0 else {
            throw ULTRANSCContractError.invalid("This Whisper model is currently in use and cannot be replaced or deleted.")
        }
    }

    private func requireVADMutable() throws {
        guard activeVADUses == 0 else {
            throw ULTRANSCContractError.invalid("The Whisper VAD model is currently in use and cannot be replaced or deleted.")
        }
    }

    private func requireImportCapacity(bytes: Int64) throws {
        guard let available = RecordingCapacity.importantUsageBytes(at: root) else { return }
        guard available > bytes + 64 * 1_024 * 1_024 else {
            throw WorkerError.insufficientStorage
        }
    }

    private func fingerprint(_ url: URL) throws -> FileFingerprint {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return FileFingerprint(
            bytes: Int64(values.fileSize ?? 0),
            modificationDate: values.contentModificationDate
        )
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 4 * 1_024 * 1_024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
