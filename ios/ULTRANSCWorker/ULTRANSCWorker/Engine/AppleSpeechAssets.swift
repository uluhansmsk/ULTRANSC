import Foundation
import Speech

enum AppleSpeechAssets {
    static func ensure(
        for module: any SpeechModule,
        progress: @escaping @Sendable (EngineProgress) -> Void
    ) async throws {
        let modules: [any SpeechModule] = [module]
        let status = await AssetInventory.status(forModules: modules)
        if status == .installed { return }
        if status == .unsupported { throw WorkerError.assetUnavailable }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else {
            if await AssetInventory.status(forModules: modules) == .installed { return }
            throw WorkerError.assetUnavailable
        }

        let downloadProgress = request.progress
        let watcher = Task {
            while !Task.isCancelled {
                progress(.downloadingAssets(downloadProgress.fractionCompleted))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { watcher.cancel() }
        do {
            try await request.downloadAndInstall()
            progress(.downloadingAssets(1))
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw WorkerError.assetDownloadFailed(error.localizedDescription)
        }
    }
}
