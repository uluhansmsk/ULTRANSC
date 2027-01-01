import SwiftUI
import UniformTypeIdentifiers

struct LabContentView: View {
    @ObservedObject var model: LabViewModel
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var showingTranscript = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    sourceCard
                    modeCard
                    if model.mode == .academic { academicCard }
                    actionCard
                    if let bundle = model.completedBundle { resultCard(bundle) }
                    if !model.history.isEmpty { historyCard }
                    if let error = model.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                            .padding().background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .frame(maxWidth: 760).padding().frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("ULTRANSC")
            .toolbar { ToolbarItem(placement: .subtitle) { Text("On-device transcription") } }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls): if let url = urls.first { model.importSelection(url) }
                case .failure(let error): model.errorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $showingExporter) {
                if let url = model.completedBundle?.url { DirectoryExporter(url: url) }
            }
            .sheet(isPresented: $showingTranscript) {
                if let result = model.completedBundle?.result { TranscriptPreview(result: result) }
            }
        }
    }

    private var sourceCard: some View {
        card("Source", icon: "waveform") {
            if let source = model.selectedSource {
                Text(source.originalFilename).font(.headline).lineLimit(2)
                Text("\(friendlyDuration(source.durationMs)) · \(ByteCountFormatter.string(fromByteCount: Int64(source.byteCount), countStyle: .file))")
                    .foregroundStyle(.secondary)
            } else { Text("No audio selected").foregroundStyle(.secondary) }
            HStack {
                Button { showingImporter = true } label: {
                    Label(model.isImporting ? "Importing…" : "Choose Audio", systemImage: "folder")
                }.buttonStyle(.borderedProminent).disabled(model.isImporting || model.isTranscribing)
                Spacer()
                Picker("Language", selection: $model.language) {
                    ForEach(LabViewModel.LanguageChoice.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().disabled(!model.canChangeLanguage)
            }
        }
    }

    private var modeCard: some View {
        card("Transcription Mode", icon: "slider.horizontal.3") {
            Picker("Mode", selection: $model.mode) {
                ForEach(TranscriptionMode.allCases) { Text($0.title).tag($0) }
            }.disabled(model.isTranscribing)
            Text(modeDescription)
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var academicCard: some View {
        card("Academic Context", icon: "graduationcap") {
            Picker("Vocabulary profile", selection: $model.selectedProfileID) {
                ForEach(model.profiles) { Text($0.name).tag($0.id) }
            }
            Toggle("Speaker is far from device", isOn: $model.academic.farField)
            Toggle("Difficult or accented speech", isOn: $model.academic.atypicalSpeech)
            LabeledContent("Vocabulary", value: "\(model.selectedProfile.normalized().terms.count) terms")
            LabeledContent("Custom language model", value: model.academic.customLanguageModelID == nil ? "Not prepared" : "Prepared")
            if let warning = model.vocabularyWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
        }
    }

    private var actionCard: some View {
        card("Current Run", icon: model.isTranscribing ? "waveform.badge.magnifyingglass" : "play.circle") {
            Text(model.status).foregroundStyle(.secondary)
            if let fraction = model.assetDownloadFraction {
                let progress = SafeProgress.fraction(fraction)
                ProgressView(value: progress.value, total: progress.total)
            }
            if model.isTranscribing, let source = model.selectedSource {
                LabeledContent("Finalized audio", value: "\(duration(model.finalizedAudioMs)) / \(duration(source.durationMs))")
                LabeledContent("Elapsed", value: duration(model.elapsedMs))
                LabeledContent("Thermal", value: model.thermalLevel.rawValue.capitalized)
                Button("Cancel", role: .destructive) { model.cancel() }.buttonStyle(.bordered)
            } else {
                Button { model.start() } label: { Label("Transcribe", systemImage: "waveform") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(model.selectedSource == nil || model.isImporting)
            }
            if let warning = model.thermalWarning {
                Label(warning, systemImage: "thermometer.high").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func resultCard(_ bundle: CompletedBundle) -> some View {
        card("Last Run", icon: "checkmark.circle.fill") {
            HStack(spacing: 28) {
                metric("Processing", duration(bundle.run.processingMs))
                metric("Audio", friendlyDuration(bundle.run.sourceDurationMs))
                metric("RTF", bundle.run.realTimeFactor.formatted(.number.precision(.fractionLength(4))))
                metric("Segments", "\(bundle.result.segments.count)")
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text("Thermal \(bundle.run.thermal.start.rawValue.capitalized) → \(bundle.run.thermal.peak.rawValue.capitalized)")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("View Transcript") { showingTranscript = true }
                Button("Export") { showingExporter = true }.buttonStyle(.borderedProminent)
            }
        }
    }

    private var historyCard: some View {
        card("Runs", icon: "clock.arrow.circlepath") {
            ForEach(model.history) { item in
                Button { model.selectHistory(item) } label: {
                    HStack {
                        Image(systemName: item.run.status == .completed ? "checkmark.circle" : "exclamationmark.circle")
                        VStack(alignment: .leading) {
                            Text(item.run.configuration.mode.capitalized)
                            Text(item.run.startedAt).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(duration(item.run.processingMs)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
                if item.id != model.history.last?.id { Divider() }
            }
        }
    }

    private func card<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.headline).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func friendlyDuration(_ milliseconds: Int) -> String {
        let minutes = max(0, milliseconds / 60_000)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    private func duration(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        return String(format: "%02d:%02d:%02d", seconds / 3_600, (seconds % 3_600) / 60, seconds % 60)
    }

    private var modeDescription: String {
        switch model.mode {
        case .fast: "Apple Speech · recommended for normal use"
        case .academic: "Apple Dictation · experimental lecture configuration"
        case .whisperSmall: "whisper.cpp Small English · experimental Metal engine"
        case .whisperMedium: "whisper.cpp Medium English · experimental and memory-intensive"
        }
    }
}

private struct TranscriptPreview: View {
    let result: TranscriptionResult
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(result.segments, id: \.index) { segment in
                VStack(alignment: .leading, spacing: 6) {
                    Text(timestamp(segment.startMs)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(segment.text).textSelection(.enabled)
                }.padding(.vertical, 4)
            }
            .navigationTitle("Transcript")
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func timestamp(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        return String(format: "%02d:%02d:%02d", seconds / 3_600, (seconds % 3_600) / 60, seconds % 60)
    }
}
