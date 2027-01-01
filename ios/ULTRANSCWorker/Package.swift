// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ULTRANSCWorker",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "ULTRANSCContract", targets: ["ULTRANSCContract"]),
    ],
    targets: [
        .target(
            name: "ULTRANSCContract",
            path: "ULTRANSCWorker",
            exclude: [
                "App", "Engine", "Playback", "Recorder", "UI", "Info.plist", "ULTRANSCWorkerApp.swift",
                "ULTRANSCWorker.entitlements", "Storage/BundleWriter.swift",
                "Storage/SourceImporter.swift", "Storage/ThermalMonitor.swift"
            ],
            sources: ["Domain", "Export/TranscriptRenderer.swift", "Storage/AppPaths.swift", "Storage/LibraryStore.swift", "Storage/ManagedSourceImporter.swift", "Storage/PendingImportStore.swift", "Storage/PreferencesStore.swift", "Storage/RunStore.swift", "Storage/WhisperModelStore.swift"]
        ),
        .testTarget(
            name: "ULTRANSCContractTests",
            dependencies: ["ULTRANSCContract"],
            path: "ULTRANSCWorkerTests",
            resources: [.process("Fixtures")]
        ),
    ]
)
