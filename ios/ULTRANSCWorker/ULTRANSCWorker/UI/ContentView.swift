import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model = WorkerViewModel()
    @State private var showingImporter = false
    @State private var showingExporter = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Source") {
                    if let source = model.selectedSource {
                        LabeledContent("File", value: source.originalFilename)
                        LabeledContent("Duration", value: duration(source.durationMs))
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(source.byteCount), countStyle: .file))
                    } else {
                        Text("No audio selected").foregroundStyle(.secondary)
                    }
                    Button("Select Audio") { showingImporter = true }
                        .disabled(model.isImporting || model.isTranscribing)
                }

                Section("Transcription") {
                    Picker("Language", selection: $model.language) {
                        ForEach(WorkerViewModel.LanguageChoice.allCases) { Text($0.title).tag($0) }
                    }
                    .disabled(model.isTranscribing)
                    LabeledContent("Engine", value: "Apple Speech")
                    Text(model.status)
                    if let fraction = model.assetDownloadFraction {
                        let progress = SafeProgress.fraction(fraction)
                        ProgressView(value: progress.value, total: progress.total)
                    }
                    if model.isTranscribing, let source = model.selectedSource {
                        LabeledContent("Finalized audio", value: "\(duration(model.finalizedAudioMs)) / \(duration(source.durationMs))")
                        LabeledContent("Elapsed", value: duration(model.elapsedMs))
                        Button("Cancel", role: .destructive) { model.cancel() }
                    } else {
                        Button("Start Transcription") { model.start() }
                            .disabled(model.selectedSource == nil || model.isImporting)
                    }
                }

                if let bundle = model.completedBundle {
                    Section("Result") {
                        LabeledContent("Segments", value: "\(bundle.result.segments.count)")
                        LabeledContent("Processing", value: duration(bundle.benchmark.processingMs))
                        LabeledContent("Real-time factor", value: bundle.benchmark.realTimeFactor.formatted(.number.precision(.fractionLength(3))))
                        Button("Export Result Bundle") { showingExporter = true }
                    }
                }

                if let error = model.errorMessage {
                    Section("Needs attention") { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("ULTRANSC Worker")
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls): if let url = urls.first { model.importSelection(url) }
                case .failure(let error): model.errorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $showingExporter) {
                if let url = model.completedBundle?.url {
                    DirectoryExporter(url: url)
                }
            }
        }
    }

    private func duration(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        return String(format: "%02d:%02d:%02d", seconds / 3_600, (seconds % 3_600) / 60, seconds % 60)
    }
}
