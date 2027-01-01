import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let statusLabel = UILabel()
    private let addButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel(); title.text = "Add to ULTRANSC"; title.font = .preferredFont(forTextStyle: .title2)
        statusLabel.text = "Ready to import audio"; statusLabel.textColor = .secondaryLabel; statusLabel.numberOfLines = 0
        addButton.setTitle("Add", for: .normal); addButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        addButton.addTarget(self, action: #selector(add), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, statusLabel, addButton]); stack.axis = .vertical; stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor), stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor), stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
    }

    @objc private func add() {
        addButton.isEnabled = false; statusLabel.text = "Copying into ULTRANSC…"
        Task {
            do { try await copyFirstAudio(); await MainActor.run { extensionContext?.completeRequest(returningItems: nil) } }
            catch { await MainActor.run { statusLabel.text = "Could not add this item: \(error.localizedDescription)"; addButton.isEnabled = true } }
        }
    }

    private func copyFirstAudio() async throws {
        let providers = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem }.flatMap { $0.attachments ?? [] } ?? []
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.audio.identifier) }) else { throw ShareError.unsupported }
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.ultransc.worker") else { throw ShareError.container }
        let importID = UUID().uuidString.lowercased()
        let directory = group.appending(path: "PendingImports/\(importID)", directoryHint: .isDirectory)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { url, error in
                guard let source = url else { continuation.resume(throwing: error ?? ShareError.unavailable); return }
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let ext = source.pathExtension.lowercased()
                    guard ["m4a", "wav", "mp3"].contains(ext) else { throw ShareError.unsupported }
                    let filename = "audio.\(ext)"
                    try FileManager.default.copyItem(at: source, to: directory.appending(path: filename))
                    let descriptor: [String: Any] = ["schema": "ultransc.pending-import", "version": 1, "import_id": importID, "created_at": ISO8601DateFormatter().string(from: Date()), "filename": filename, "original_filename": source.lastPathComponent, "origin": "ipad_share"]
                    let data = try JSONSerialization.data(withJSONObject: descriptor, options: [.prettyPrinted, .sortedKeys]) + Data([0x0a])
                    try data.write(to: directory.appending(path: "pending.json"), options: .atomic)
                    continuation.resume()
                } catch {
                    try? FileManager.default.removeItem(at: directory)
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

private enum ShareError: LocalizedError {
    case unsupported, unavailable, container
    var errorDescription: String? { switch self { case .unsupported: "Choose an M4A, WAV, or MP3 audio file."; case .unavailable: "The source application did not provide the audio file."; case .container: "The shared ULTRANSC container is unavailable." } }
}
