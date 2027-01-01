import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct LaunchView: View {
    @StateObject private var launcher = AppLauncher()

    var body: some View {
        switch launcher.state {
        case .ready(let model): MainContentView(model: model)
        case .failed(let reason):
            ContentUnavailableView {
                Label("ULTRANSC Can't Open Its Storage", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text("Nothing was deleted. Free up some space or restart the iPad, then try again.\n\n\(reason)")
            } actions: {
                Button("Try Again") { launcher.retry() }.buttonStyle(.borderedProminent)
            }
        }
    }
}

struct MainContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { Optional(model.destination) },
                set: { if let destination = $0 { model.selectTopLevel(destination) } }
            )) {
                sidebarRow("Library", icon: "books.vertical", destination: .library)
                sidebarRow("Record", icon: "record.circle", destination: .record)
                sidebarRow("Settings", icon: "gearshape", destination: .settings)
            }
            .navigationTitle("ULTRANSC")
            .safeAreaInset(edge: .bottom) {
                Button { importing = true } label: { Label("Import Audio", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.bordered).padding()
            }
        } detail: {
            NavigationStack {
                switch model.destination {
                case .record: RecorderScreen(model: model)
                case .library: LibraryScreen(model: model)
                case .settings: SettingsScreen(model: model)
                }
            }
            .id(model.detailNavigationID)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.importFiles(urls) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .alert("ULTRANSC", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(isPresented: $model.accurateSetupRequested) {
            NavigationStack { AccurateSettingsScreen(model: model, presentedAsSheet: true) }
        }
        .task { await model.refresh(); await model.consumePendingImports() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.consumePendingImports(); await model.refresh() } }
        }
        .onOpenURL { url in Task { await model.openURL(url) } }
    }

    private func sidebarRow(_ title: String, icon: String, destination: AppModel.Destination) -> some View {
        Label(title, systemImage: icon)
            .tag(destination)
            .accessibilityAddTraits(model.destination == destination ? .isSelected : [])
    }
}

private struct RecorderScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var recorder: LectureRecorder
    @State private var title = ""
    @State private var contextID: String
    @State private var recoveryPreviewID: String?

    init(model: AppModel) {
        self.model = model
        recorder = model.recorder
        _contextID = State(initialValue: model.preferences.preferences.defaultContextID)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Image(systemName: recorder.state == .recording ? "waveform.circle.fill" : "record.circle")
                        .font(.system(size: 64)).foregroundStyle(recorder.state == .recording ? Color.red : Color.accentColor)
                    Text(clock(recorder.elapsedMs)).font(.system(.largeTitle, design: .rounded)).monospacedDigit()
                    Text(recorder.state.rawValue.capitalized).foregroundStyle(.secondary)
                }.accessibilityElement(children: .combine)

                if recorder.state == .idle || recorder.state == .failed {
                    VStack(alignment: .leading) {
                        TextField("Optional title", text: $title)
                        Picker("Context", selection: $contextID) {
                            ForEach(model.preferences.contexts) { Text($0.name).tag($0.id) }
                        }
                    }.formCard("New Recording", icon: "mic")
                    Button {
                        let context = model.preferences.contexts.first { $0.id == contextID }
                        Task {
                            await model.startRecording(
                                title: title.nilIfBlank ?? context?.titlePrefix,
                                contextID: contextID
                            )
                        }
                    } label: { Label("Record", systemImage: "record.circle.fill") }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(.red)
                    .disabled(model.transcription.isTranscribing)
                } else if recorder.state == .recording || recorder.state == .paused || recorder.state == .interrupted {
                    VStack(alignment: .leading, spacing: 12) {
                        let progress = SafeProgress.fraction(recorder.level)
                        ProgressView(value: progress.value, total: progress.total)
                        LabeledContent("Input", value: recorder.inputName)
                        LabeledContent("Quality", value: "Lecture · AAC mono · 96 kbps")
                        Label(recordingHealthTitle(recorder.health.status), systemImage: recordingHealthIcon(recorder.health.status))
                            .foregroundStyle(recordingHealthColor(recorder.health.status))
                        if recorder.health.fileBytes > 0 {
                            LabeledContent("Written", value: ByteCountFormatter.string(fromByteCount: recorder.health.fileBytes, countStyle: .file))
                        }
                    }.formCard("Recording", icon: "waveform")
                    HStack {
                        if recorder.state == .recording { Button("Pause", systemImage: "pause.fill") { recorder.pause() } }
                        else { Button("Resume", systemImage: "play.fill") { recorder.resume() } }
                        Button("Stop", systemImage: "stop.fill", role: .destructive) { recorder.stop() }
                    }.buttonStyle(.bordered).controlSize(.large)
                } else if recorder.state == .completed {
                    ContentUnavailableView("Recording Complete", systemImage: "checkmark.circle", description: Text("Adding the finalized recording to your Library."))
                } else {
                    ProgressView(recorder.state == .finalizing ? "Finalizing audio…" : "Preparing recorder…")
                }

                if let warning = recorder.warning { Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let failure = recorder.failure { Label(failure, systemImage: "xmark.octagon").foregroundStyle(.red) }
                if !model.recovered.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.recovered) { item in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                VStack(alignment: .leading) {
                                    Text(item.session.title ?? "Recovered Recording")
                                    Text(item.durationMs > 0 ? clock(item.durationMs) : "Duration unavailable").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                }
                                switch item.readability {
                                case .readable:
                                    HStack {
                                        Button("Keep") { Task { await model.keepRecovered(item) } }
                                        Button("Play") {
                                            model.player.load(item.audioURL)
                                            model.player.toggle()
                                            recoveryPreviewID = item.id
                                        }
                                        Button("Transcribe") { Task { await model.keepRecovered(item, transcribeAfterAdoption: true) } }
                                    }.buttonStyle(.bordered)
                                case .unreadable(let reason):
                                    Label("Audio could not be opened normally: \(reason)", systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(.orange)
                                    HStack {
                                        Button("Attempt Recovery") { Task { await model.refresh() } }
                                        ShareLink(item: item.audioURL) { Label("Export Raw File", systemImage: "square.and.arrow.up") }
                                    }.buttonStyle(.bordered)
                                }
                                Button("Delete", role: .destructive) { Task { await model.deleteRecovered(item) } }
                                if recoveryPreviewID == item.id { PlayerControls(player: model.player) }
                            }
                        }
                    }.formCard("Recovered Recordings", icon: "lifepreserver")
                }
            }.frame(maxWidth: 720).padding(24).frame(maxWidth: .infinity)
        }.navigationTitle("Record")
    }
}

private struct LibraryScreen: View {
    @ObservedObject var model: AppModel
    @SceneStorage("ultransc.library.search") private var search = ""
    @SceneStorage("ultransc.library.filter") private var filterRaw = LibraryFilter.all.rawValue
    @State private var importing = false

    private var filter: LibraryFilter { LibraryFilter(rawValue: filterRaw) ?? .all }

    private var matches: [LibraryItem] {
        model.library.filter { item in
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let textMatch = query.isEmpty || item.metadata.title.localizedCaseInsensitiveContains(query)
                || (item.metadata.course?.localizedCaseInsensitiveContains(query) ?? false)
            let filterMatch = switch filter {
            case .all: true
            case .recorded: item.metadata.origin == ManagedSourceOrigin.ipadRecorder.rawValue
            case .imported: item.metadata.origin != ManagedSourceOrigin.ipadRecorder.rawValue
            case .transcribed: item.isTranscribed
            case .needsAttention: item.lifecycleState == .failed
            }
            return textMatch && filterMatch
        }
    }

    var body: some View {
        Group {
            if model.library.isEmpty && model.legacyLibrary.isEmpty && model.intakeRecords.isEmpty {
                ContentUnavailableView {
                    Label("No recordings yet", systemImage: "waveform")
                } description: { Text("Record a lecture or import audio to get started.") } actions: {
                    Button("Record") { model.selectTopLevel(.record) }
                    Button("Import Audio") { importing = true }
                }
            } else {
                List {
                    if !model.intakeRecords.isEmpty {
                        Section("Imports") { ForEach(model.intakeRecords) { IntakeRow(model: model, record: $0) } }
                    }
                    if !matches.isEmpty {
                        Section("Sources") {
                            ForEach(matches) { item in
                                NavigationLink {
                                    SourceDetailScreen(model: model, jobID: item.jobID)
                                } label: {
                                    LibraryRow(item: item, transcription: model.transcription)
                                }
                            }
                        }
                    }
                    if !model.legacyLibrary.isEmpty {
                        Section("Previous ULTRANSC Data") {
                            ForEach(model.legacyLibrary) { item in
                                NavigationLink { LegacyDetailScreen(model: model, item: item) } label: { LegacyRow(item: item) }
                            }
                        }
                    }
                }.searchable(text: $search, prompt: "Search title or course")
            }
        }
        .navigationTitle("Library")
        .toolbar {
            Menu("Filter", systemImage: "line.3.horizontal.decrease.circle") {
                Picker("Filter", selection: Binding(
                    get: { filter }, set: { filterRaw = $0.rawValue }
                )) { ForEach(LibraryFilter.allCases) { Text($0.title).tag($0) } }
            }
            Button("Import", systemImage: "square.and.arrow.down") { importing = true }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.importFiles(urls) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
    }
}

private struct IntakeRow: View {
    @ObservedObject var model: AppModel
    let record: IntakeRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: record.stage == .failed || record.stage == .interrupted ? "exclamationmark.triangle.fill" : "arrow.down.circle")
                    .foregroundStyle(record.stage == .failed || record.stage == .interrupted ? Color.orange : Color.accentColor)
                Text(record.originalFilename).font(.headline)
                Spacer()
                Text(intakeTitle(record.stage)).foregroundStyle(.secondary)
            }
            if let error = record.error { Text(error).font(.caption).foregroundStyle(.secondary) }
            if record.stage == .failed || record.stage == .interrupted {
                HStack {
                    Button("Retry") { Task { await model.retryIntake(record) } }
                    Button("Remove", role: .destructive) { Task { await model.removeIntake(record) } }
                }.buttonStyle(.bordered)
            } else { ProgressView() }
        }.padding(.vertical, 4)
    }
}

private struct LibraryRow: View {
    let item: LibraryItem
    @ObservedObject var transcription: LabViewModel
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.metadata.origin == ManagedSourceOrigin.ipadRecorder.rawValue ? "mic.fill" : "waveform")
                .frame(width: 36, height: 36).background(.quaternary, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(item.metadata.title).font(.headline)
                Text([durationLabel(item.metadata.durationMs), originLabel(item.metadata.origin), createdLabel(item.metadata.createdAt)].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                if transcription.isTranscribing && transcription.selectedSource?.jobID == item.jobID {
                    Text("\(transcription.mode.title) · Transcribing").font(.caption).foregroundStyle(.blue)
                } else if let run = item.latestRun {
                    Text("\(libraryRunTitle(run)) · \(run.status.rawValue.capitalized)")
                        .font(.caption).foregroundStyle(run.status == .completed ? .green : .secondary)
                } else { Text("Not transcribed").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
        }.padding(.vertical, 5).contentShape(Rectangle())
    }
}

private struct LegacyRow: View {
    let item: LegacyLibraryItem
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.kind == .legacyImport ? "waveform" : "doc.text")
                .frame(width: 36, height: 36).background(.quaternary, in: Circle())
            VStack(alignment: .leading) {
                Text(item.title).font(.headline)
                Text(item.kind == .legacyImport ? "Previous audio import" : "Previous transcript result")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if item.adoptionID != nil { Text("Added").font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 4)
    }
}

private struct SourceDetailScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var transcription: LabViewModel
    @ObservedObject private var player: AudioPlayerController
    let jobID: String
    @State private var source: ImportedSource?
    @State private var metadata: ManagedSourceMetadata?
    @State private var runs: [RunHistoryItem] = []
    @State private var exportURL: URL?
    @State private var showingDelete = false

    init(model: AppModel, jobID: String) {
        self.model = model; self.jobID = jobID
        transcription = model.transcription; player = model.player
    }

    private var thisSourceIsTranscribing: Bool { transcription.isTranscribing && transcription.selectedSource?.jobID == jobID }
    private var defaultPreset: TranscriptionPreset { model.preferences.preferences.defaultPreset }
    private func isSupported(_ preset: TranscriptionPreset) -> Bool {
        source.map { preset.supports(language: $0.job.language) } ?? true
    }

    var body: some View {
        List {
            if let metadata, let source {
                Section {
                    LabeledContent("Duration", value: durationLabel(source.durationMs))
                    LabeledContent("Source", value: originLabel(metadata.origin))
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(source.byteCount), countStyle: .file))
                } header: { Text(metadata.title) }
                Section("Playback") { PlayerControls(player: player) }
            }

            Section("Transcription") {
                if runs.isEmpty { Text("No transcript yet.").foregroundStyle(.secondary) }
                Button {
                    Task { await model.transcribe(jobID: jobID, preset: defaultPreset) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(runs.isEmpty ? "Transcribe" : "Transcribe Again", systemImage: "waveform.badge.plus")
                        Text("\(defaultPreset.title) · \(defaultPreset.subtitle)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(source == nil || transcription.isTranscribing || !isSupported(defaultPreset))
                Menu("Transcribe With…", systemImage: "ellipsis.circle") {
                    ForEach(TranscriptionPreset.allCases) { preset in
                        Button(presetMenuTitle(preset)) {
                            Task { await model.transcribe(jobID: jobID, preset: preset, explicitChoice: true) }
                        }
                        .disabled(!isSupported(preset))
                    }
                    Divider()
                    Menu("Advanced") {
                        Button("Whisper Engine Lab · Experimental") {
                            Task { await model.transcribeExperimentalWhisper(jobID: jobID) }
                        }
                    }
                }.disabled(source == nil || transcription.isTranscribing)
                if !isSupported(.accurate) {
                    Label("Accurate works with English only. Use Fast for this audio.", systemImage: "globe")
                        .font(.caption).foregroundStyle(.secondary)
                } else if defaultPreset == .accurate,
                   transcription.availability(for: .accurate) != .available {
                    Label(accurateAvailabilityText(transcription.availability(for: .accurate)), systemImage: "externaldrive.badge.exclamationmark")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if thisSourceIsTranscribing {
                    if let fraction = transcription.assetDownloadFraction {
                        let progress = SafeProgress.fraction(fraction)
                        ProgressView(value: progress.value, total: progress.total)
                    } else {
                        let progress = SafeProgress(value: Double(transcription.finalizedAudioMs), total: Double(source?.durationMs ?? 0))
                        ProgressView(value: progress.value, total: progress.total)
                    }
                    Text(transcription.status).font(.caption).foregroundStyle(.secondary)
                } else if transcription.isTranscribing {
                    Text("Another source is currently transcribing.").font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Runs") {
                ForEach(runs) { item in
                    Group {
                        if item.hasReadableTranscript {
                            NavigationLink {
                                LazyTranscriptReader(run: item.run, quality: item.quality, runURL: item.url, player: player, initialShowTimestamps: model.preferences.preferences.showTimestamps)
                            } label: { runSummary(item) }
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                runSummary(item)
                                if item.run.status == .failed {
                                    if let details = item.failure?.details {
                                        LabeledContent("Stage", value: details.stage.rawValue)
                                        Text(details.message).font(.caption).foregroundStyle(.secondary)
                                        DisclosureGroup("Details") {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text("Backend: \(details.requestedBackend)")
                                                Text("Model exists: \(details.modelExists ? "Yes" : "No")")
                                                Text("SHA-256: \(details.modelHashStatus.rawValue)")
                                                Text("Context initialized: \(details.contextInitialized ? "Yes" : "No")")
                                                if let code = details.returnCode { Text("Return code: \(code)") }
                                            }.font(.caption).textSelection(.enabled)
                                        }
                                    } else if let failure = item.run.failure {
                                        Text(failure).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Button("Retry") {
                                        Task { await model.retryRun(jobID: jobID, run: item.run) }
                                    }.buttonStyle(.bordered)
                                } else if item.run.status == .completed {
                                    Label("Transcript output is missing or invalid.", systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .swipeActions { Button("Delete", role: .destructive) { Task { await model.deleteRun(jobID: jobID, runID: item.run.runID); await reload() } } }
                    .swipeActions(edge: .leading) {
                        Button("Export", systemImage: "square.and.arrow.up") { exportURL = item.url }.tint(.blue)
                    }
                }
            }

            if metadata != nil {
                Section("Details") {
                    TextField("Title", text: Binding(get: { metadata?.title ?? "" }, set: { metadata?.title = $0 }))
                    TextField("Course", text: Binding(get: { metadata?.course ?? "" }, set: { metadata?.course = $0.nilIfBlank }))
                    TextField("Lecture", text: Binding(get: { metadata?.lecture ?? "" }, set: { metadata?.lecture = $0.nilIfBlank }))
                    TextField("Professor", text: Binding(get: { metadata?.professor ?? "" }, set: { metadata?.professor = $0.nilIfBlank }))
                    Button("Save") { if let metadata { Task { await model.updateMetadata(metadata) } } }
                }
            }
            Section("Storage") {
                if let source { ShareLink(item: source.localURL) { Label("Export Audio", systemImage: "square.and.arrow.up") } }
                Button("Delete Source and Runs", role: .destructive) { showingDelete = true }
            }
        }
        .navigationTitle(metadata?.title ?? "Source")
        .task { await reload() }
        .onChange(of: transcription.isTranscribing) { wasRunning, running in if wasRunning && !running { Task { await reload(); await model.refresh() } } }
        .onDisappear { player.stop() }
        .confirmationDialog("Delete this source, its audio, and every run?", isPresented: $showingDelete, titleVisibility: .visible) {
            Button("Delete Source and Runs", role: .destructive) { Task { await model.deleteSource(jobID: jobID) } }
        }
        .sheet(item: Binding(get: { exportURL.map(ExportLocation.init) }, set: { if $0 == nil { exportURL = nil } })) { DirectoryExporter(url: $0.url) }
    }

    private func reload() async {
        source = await model.loadSource(jobID: jobID)
        metadata = await model.loadMetadata(jobID: jobID)
        runs = await model.runHistory(jobID: jobID)
        if let source { player.load(source.localURL) }
    }

    private func runSummary(_ item: RunHistoryItem) -> some View {
        VStack(alignment: .leading) {
            Text(runProductTitle(item.run))
            Text("\(item.run.status.rawValue.capitalized)\(item.hasQualityWarning ? " · Warning" : "") · \(clock(item.run.processingMs))")
                .font(.caption).foregroundStyle(.secondary)
            if item.hasQualityWarning {
                Label("Possible repetition loop detected", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

private struct LegacyDetailScreen: View {
    @ObservedObject var model: AppModel
    let item: LegacyLibraryItem
    var body: some View {
        List {
            Section("Previous ULTRANSC Data") {
                LabeledContent("Type", value: item.kind == .legacyImport ? "Audio import" : "Transcript result")
                if !item.canonicalResultIsValid && item.kind == .legacyBundle {
                    Label("This result is malformed and cannot be opened as a canonical transcript.", systemImage: "exclamationmark.triangle")
                }
            }
            if let resultURL = item.resultURL, item.canonicalResultIsValid {
                NavigationLink("View Transcript") { LegacyTranscriptReader(resultURL: resultURL) }
            }
            if item.audioURL != nil {
                Button("Add to Library") { Task { await model.adoptLegacy(item) } }.disabled(item.adoptionID != nil)
            }
        }.navigationTitle(item.title)
    }
}

private struct PlayerControls: View {
    @ObservedObject var player: AudioPlayerController
    var body: some View {
        VStack {
            let progress = SafeProgress(value: Double(player.positionMs), total: Double(player.durationMs))
            Slider(value: Binding(get: { progress.value }, set: { player.seek(milliseconds: Int($0)) }), in: 0...progress.total)
            HStack { Text(clock(player.positionMs)); Spacer(); Text(clock(player.durationMs)) }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 26) {
                Button { player.skip(seconds: -15) } label: { Image(systemName: "gobackward.15") }.accessibilityLabel("Back 15 seconds")
                Button { player.toggle() } label: { Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.largeTitle) }.accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button { player.skip(seconds: 15) } label: { Image(systemName: "goforward.15") }.accessibilityLabel("Forward 15 seconds")
                Picker("Speed", selection: $player.rate) { ForEach([0.75, 1, 1.25, 1.5, 2], id: \.self) { Text("\($0.formatted())×").tag(Float($0)) } }.labelsHidden()
            }.buttonStyle(.plain)
        }
    }
}

private struct TranscriptReader: View {
    let result: TranscriptionResult
    let run: RunMetadata?
    let quality: TranscriptQualityDocument?
    @ObservedObject var player: AudioPlayerController
    @State private var query = ""
    @State private var showTimestamps: Bool
    init(result: TranscriptionResult, run: RunMetadata? = nil, quality: TranscriptQualityDocument? = nil, player: AudioPlayerController, initialShowTimestamps: Bool) {
        self.result = result; self.run = run; self.quality = quality; self.player = player; _showTimestamps = State(initialValue: initialShowTimestamps)
    }
    private var segments: [TranscriptSegment] { query.isEmpty ? result.segments : result.segments.filter { $0.text.localizedCaseInsensitiveContains(query) } }
    var body: some View {
        VStack(spacing: 0) {
            if let run { RunComparisonHeader(run: run, result: result, quality: quality).padding(.horizontal).padding(.top, 8) }
            PlayerControls(player: player).padding()
            List(segments, id: \.index) { segment in
                Button { player.seek(milliseconds: segment.startMs) } label: { TranscriptSegmentRow(segment: segment, showTimestamp: showTimestamps) }
                    .buttonStyle(.plain)
                    .listRowBackground(TranscriptNavigation.activeSegmentIndex(at: Double(player.positionMs) / 1_000, segments: result.segments) == segment.index ? Color.accentColor.opacity(0.12) : Color.clear)
            }
        }
        .navigationTitle("Transcript").searchable(text: $query)
        .toolbar { Menu("Transcript", systemImage: "ellipsis.circle") {
            Toggle("Show Timestamps", isOn: $showTimestamps)
            Button("Copy Entire Transcript") { UIPasteboard.general.string = TranscriptRenderer.txt(result) }
        } }
    }
}

private struct LazyTranscriptReader: View {
    let run: RunMetadata
    let quality: TranscriptQualityDocument?
    let runURL: URL
    @ObservedObject var player: AudioPlayerController
    let initialShowTimestamps: Bool
    @State private var result: TranscriptionResult?
    @State private var errorMessage: String?
    var body: some View {
        Group {
            if let result { TranscriptReader(result: result, run: run, quality: quality, player: player, initialShowTimestamps: initialShowTimestamps) }
            else if let errorMessage { ContentUnavailableView("Transcript Unavailable", systemImage: "exclamationmark.triangle", description: Text(errorMessage)) }
            else { ProgressView("Loading transcript…") }
        }.task { await load(runURL.appending(path: "result.json")) }
    }
    private func load(_ url: URL) async {
        guard result == nil else { return }
        do { result = try await Task.detached { try JSONDecoder().decode(TranscriptionResult.self, from: Data(contentsOf: url)) }.value }
        catch { errorMessage = error.localizedDescription }
    }
}

private struct RunComparisonHeader: View {
    let run: RunMetadata
    let result: TranscriptionResult
    let quality: TranscriptQualityDocument?
    private var wordCount: Int { result.segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } }
    private var coverageMs: Int { result.segments.last?.endMs ?? 0 }
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 4) {
            GridRow { metric("Mode", runProductTitle(run)); metric("RTF", run.realTimeFactor.formatted(.number.precision(.fractionLength(4)))) }
            GridRow { metric("Engine", runTechnicalTitle(run)); metric("Configuration", run.configuration.whisperExperimentID ?? "Standard") }
            GridRow { metric("Processing", clock(run.processingMs)); metric("Backend", run.runtime?.requestedBackend ?? "Native") }
            GridRow { metric("Segments", "\(result.segments.count)"); metric("Words", "\(wordCount)") }
            GridRow { metric("Coverage", clock(coverageMs)); metric("Thermal peak", run.thermal.peak.rawValue.capitalized) }
            if let runtime = run.runtime {
                GridRow { metric("Context carry", runtime.noContext == true ? "Off" : "On"); metric("VAD", runtime.vadEnabled == true ? "On" : "Off") }
                GridRow { metric("Flash attention", runtime.flashAttention == true ? "On" : "Off"); metric("Text context", runtime.nMaxTextContext.map(String.init) ?? "Default") }
            }
            if let quality, quality.repetitionWarning {
                GridRow { metric("Quality", "Repetition warning"); metric("Repeated phrase", quality.dominantNGram ?? "Segment loop") }
                GridRow { metric("Phrase count", "\(quality.dominantNGramCount)"); metric("Estimated share", quality.estimatedWordFraction.formatted(.percent.precision(.fractionLength(1)))) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading) { Text(value).font(.subheadline.weight(.semibold)); Text(title).font(.caption).foregroundStyle(.secondary) }
    }
}

private struct LegacyTranscriptReader: View {
    let resultURL: URL
    @State private var result: TranscriptionResult?
    @State private var errorMessage: String?
    var body: some View {
        Group {
            if let result { List(result.segments, id: \.index) { TranscriptSegmentRow(segment: $0, showTimestamp: true) } }
            else if let errorMessage { ContentUnavailableView("Transcript Unavailable", systemImage: "exclamationmark.triangle", description: Text(errorMessage)) }
            else { ProgressView("Loading transcript…") }
        }.navigationTitle("Previous Transcript").task {
            do { result = try await Task.detached { try JSONDecoder().decode(TranscriptionResult.self, from: Data(contentsOf: resultURL)) }.value }
            catch { errorMessage = error.localizedDescription }
        }
    }
}

private struct TranscriptSegmentRow: View {
    let segment: TranscriptSegment
    let showTimestamp: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showTimestamp { Text(clock(segment.startMs)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            Text(segment.text).foregroundStyle(.primary).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
    }
}

private struct SettingsScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var store: PreferencesStore
    @State private var newContextName = ""
    init(model: AppModel) { self.model = model; store = model.preferences }
    var body: some View {
        Form {
            Section("Transcription") {
                Picker("Default language", selection: binding(\.defaultLanguage)) { Text("English").tag("en-US"); Text("Italian").tag("it-IT") }
                Picker("Default Transcription Mode", selection: binding(\.defaultPreset)) {
                    ForEach(TranscriptionPreset.allCases) { Text(presetMenuTitle($0)).tag($0) }
                }
                LabeledContent("Fast", value: "Apple Speech · Recommended")
                NavigationLink {
                    AccurateSettingsScreen(model: model)
                } label: {
                    LabeledContent("Accurate", value: accurateAvailabilityShort(model.transcription.availability(for: .accurate)))
                }
                LabeledContent("Academic", value: "Apple Dictation · Experimental")
                Picker("Default vocabulary", selection: binding(\.defaultVocabularyProfileID)) { ForEach(VocabularyProfile.builtIns) { Text($0.name).tag($0.id) } }
                Toggle("Keep screen awake while transcribing", isOn: binding(\.keepScreenAwakeWhileTranscribing))
            }
            Section("Recording") {
                Toggle("Automatically transcribe completed recordings", isOn: binding(\.autoTranscribeRecordings))
                if store.preferences.autoTranscribeRecordings {
                    LabeledContent("Mode", value: "Use Default Mode")
                }
                Picker("Default context", selection: binding(\.defaultContextID)) { ForEach(store.contexts) { Text($0.name).tag($0.id) } }
                LabeledContent("Quality", value: "Lecture")
                Text("AAC-LC · mono · active input sample rate · 96 kbps (preferred)").font(.caption).foregroundStyle(.secondary)
            }
            Section("Transcript") { Toggle("Show timestamps", isOn: binding(\.showTimestamps)) }
            Section("Saved Contexts") {
                ForEach(store.contexts) { context in NavigationLink(context.name) { ContextEditor(store: store, context: context) } }
                .onDelete { offsets in for index in offsets where store.contexts[index].id != "general" { store.removeContext(id: store.contexts[index].id) } }
                HStack {
                    TextField("New context", text: $newContextName)
                    Button("Add") {
                        guard let name = newContextName.nilIfBlank else { return }
                        store.upsert(SavedContext(id: UUID().uuidString.lowercased(), name: name, language: store.preferences.defaultLanguage, preferredMode: store.preferences.defaultPreset.mode, vocabularyProfileID: store.preferences.defaultVocabularyProfileID, professor: nil, titlePrefix: nil))
                        newContextName = ""
                    }
                }
            }
            Section("Storage") {
                LabeledContent("Sources", value: "\(model.storage.sourceCount)")
                LabeledContent("Audio", value: ByteCountFormatter.string(fromByteCount: model.storage.audioBytes, countStyle: .file))
                LabeledContent("Generated files", value: ByteCountFormatter.string(fromByteCount: model.storage.generatedBytes, countStyle: .file))
            }
            Section("Advanced") { NavigationLink("Diagnostics") { DiagnosticsScreen(model: model) } }
        }.navigationTitle("Settings")
    }
    private func binding<Value>(_ keyPath: WritableKeyPath<AppPreferences, Value>) -> Binding<Value> {
        Binding(get: { store.preferences[keyPath: keyPath] }, set: { store.update(keyPath, to: $0) })
    }
}

private struct AccurateSettingsScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var transcription: LabViewModel
    let presentedAsSheet: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var importingWhisperModel = false
    @State private var importingVADModel = false

    init(model: AppModel, presentedAsSheet: Bool = false) {
        self.model = model
        transcription = model.transcription
        self.presentedAsSheet = presentedAsSheet
    }

    private var small: WhisperModelStatus? {
        transcription.whisperModels.first { $0.model.id == .smallEnglish }
    }

    var body: some View {
        Form {
            Section {
                Text("Accurate transcription uses Whisper Small and Silero voice activity detection entirely on this iPad. It uses the physically validated long-form configuration. English only for now.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Required Models") {
                modelRow(
                    title: "Whisper Small English",
                    installed: small?.installed == true,
                    bytes: small?.model.expectedBytes ?? WhisperModel.smallEnglish.expectedBytes,
                    importAction: { importingWhisperModel = true },
                    deleteAction: { Task { await transcription.removeWhisperModel(.smallEnglish) } }
                )
                let vad = transcription.whisperVADModel
                modelRow(
                    title: "Silero VAD",
                    installed: vad?.installed == true,
                    bytes: vad?.model.expectedBytes ?? WhisperVADModel.sileroV620.expectedBytes,
                    importAction: { importingVADModel = true },
                    deleteAction: { Task { await transcription.removeWhisperVADModel() } }
                )
            }
            Section("Status") {
                Label(
                    accurateAvailabilityText(transcription.availability(for: .accurate)),
                    systemImage: transcription.availability(for: .accurate).isAvailable ? "checkmark.circle.fill" : "externaldrive.badge.exclamationmark"
                ).foregroundStyle(transcription.availability(for: .accurate).isAvailable ? Color.green : Color.secondary)
                Text("Imported files are accepted only after exact size and SHA-256 verification.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Advanced") {
                NavigationLink("Accurate Advanced Settings") {
                    AccurateAdvancedSettingsScreen(transcription: transcription)
                }
                Text("Advanced settings affect only explicitly Experimental Whisper runs. They never alter Accurate.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Accurate")
        .toolbar {
            if presentedAsSheet { Button("Done") { dismiss() } }
        }
        .task { await transcription.refreshWhisperModels() }
        .fileImporter(isPresented: $importingWhisperModel, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await transcription.installWhisperModel(.smallEnglish, from: url) }
            } else if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
        .fileImporter(isPresented: $importingVADModel, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await transcription.installWhisperVADModel(from: url) }
            } else if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
        .alert("Accurate Setup", isPresented: Binding(
            get: { transcription.errorMessage != nil },
            set: { if !$0 { transcription.errorMessage = nil } }
        )) {
            Button("OK") { transcription.errorMessage = nil }
        } message: { Text(transcription.errorMessage ?? "") }
    }

    @ViewBuilder
    private func modelRow(
        title: String, installed: Bool, bytes: Int64,
        importAction: @escaping () -> Void, deleteAction: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(title, value: installed ? "Installed" : "Not Installed")
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(installed ? "Replace" : "Import Model", action: importAction)
                if installed { Button("Delete", role: .destructive, action: deleteAction) }
            }
        }
    }
}

private struct AccurateAdvancedSettingsScreen: View {
    @ObservedObject var transcription: LabViewModel
    var body: some View {
        Form {
            Section {
                Text("These controls configure Whisper Engine Lab runs only. Accurate always remains Small + Metal + Flash Attention + context off + VAD on.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Experimental Whisper") {
                Picker("Backend", selection: $transcription.whisperBackend) {
                    ForEach(WhisperBackend.availableExperimentalCases) { Text($0.title).tag($0) }
                }
                Toggle("Flash Attention", isOn: $transcription.whisperFlashAttention)
                    .disabled(!transcription.whisperBackend.requestsGPU)
                Toggle("Use vocabulary as initial prompt", isOn: $transcription.whisperUseVocabularyPrompt)
                Toggle("Carry previous transcription context", isOn: $transcription.whisperCarryPreviousContext)
                Toggle("Voice activity detection", isOn: $transcription.whisperVADEnabled)
                LabeledContent("Experiment", value: experimentalWhisperOptions(transcription).experimentID)
                Toggle("Limit previous text context", isOn: Binding(
                    get: { transcription.whisperMaxTextContext != nil },
                    set: { transcription.whisperMaxTextContext = $0 ? 224 : nil }
                ))
                if transcription.whisperMaxTextContext != nil {
                    Stepper("Maximum text context: \(transcription.whisperMaxTextContext ?? 224)", value: Binding(
                        get: { transcription.whisperMaxTextContext ?? 224 },
                        set: { transcription.whisperMaxTextContext = $0 }
                    ), in: 32...16_384, step: 32)
                }
            }
        }.navigationTitle("Accurate Advanced")
    }
}

private struct DiagnosticsScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var recorder: LectureRecorder
    @ObservedObject private var transcription: LabViewModel
    init(model: AppModel) { self.model = model; recorder = model.recorder; transcription = model.transcription }
    var body: some View {
        Form {
            Section("Audio Session") {
                LabeledContent("Permission", value: microphonePermission)
                LabeledContent("Category", value: recorder.diagnostic.category)
                LabeledContent("Mode", value: recorder.diagnostic.mode)
                LabeledContent("Sample rate", value: "\(recorder.diagnostic.sampleRate.formatted()) Hz")
                LabeledContent("Input channels", value: "\(recorder.diagnostic.inputChannels)")
                LabeledContent("Current input", value: recorder.diagnostic.currentInput)
                LabeledContent("Route", value: recorder.diagnostic.route)
                ForEach(recorder.diagnostic.availableInputs, id: \.self) { Text($0).font(.caption) }
            }
            Section("Recorder") {
                LabeledContent("Destination", value: recorder.diagnostic.destinationFilename ?? "Not prepared")
                LabeledContent("Settings", value: recorder.diagnostic.recorderSettings)
                LabeledContent("Last setup stage", value: recorder.diagnostic.stage.rawValue)
                LabeledContent("Fallback used", value: recorder.diagnostic.usedFallback ? "Yes" : "No")
                if let status = recorder.diagnostic.osStatus { LabeledContent("OSStatus", value: "\(status)") }
                if let message = recorder.diagnostic.message { Text(message).font(.caption).textSelection(.enabled) }
                if !recorder.lifecycleDiagnostics.isEmpty {
                    DisclosureGroup("Lifecycle") {
                        ForEach(recorder.lifecycleDiagnostics.suffix(20)) { event in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(event.at) · \(event.event)").font(.caption.monospaced())
                                Text("state=\(event.recorderState.rawValue) category=\(event.category) mode=\(event.mode) rate=\(event.sampleRate.formatted()) channels=\(event.inputChannels)")
                                Text("input=\(event.input) route=\(event.route.isEmpty ? "none" : event.route)")
                                if let player = event.playerPlaying, let transcription = event.transcriptionActive {
                                    Text("player=\(player ? "playing" : "idle") transcription=\(transcription ? "active" : "idle")")
                                }
                            }
                            .font(.caption)
                            .textSelection(.enabled)
                        }
                    }
                }
            }
            Section("Recording Safety") {
                LabeledContent("Backend", value: "AVAudioRecorder · Stable")
                LabeledContent("Health", value: recordingHealthTitle(recorder.health.status))
                LabeledContent("File", value: recorder.health.fileExists ? "Present" : "Not active")
                LabeledContent("Written", value: ByteCountFormatter.string(fromByteCount: recorder.health.fileBytes, countStyle: .file))
                if let capacity = recorder.health.availableCapacityBytes {
                    LabeledContent("Available storage", value: ByteCountFormatter.string(fromByteCount: capacity, countStyle: .file))
                }
                LabeledContent("Experimental backend", value: "Fragmented AVAssetWriter · Not selected")
                Text("The fragmented backend uses a 1-second initial fragment and 10-second subsequent fragments. It remains isolated until physical-device crash, power, and audio-quality testing passes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Imports") {
                LabeledContent("Active or interrupted", value: "\(model.intakeRecords.count)")
                LabeledContent("Pending Share imports", value: "\(model.pendingCount)")
                ForEach(model.intakeRecords) { record in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.originalFilename).font(.headline)
                        Text("Source: \(originLabel(record.mechanism))")
                        Text("Stage: \(intakeTitle(record.stage))")
                        Text("Age: \(intakeAge(record))")
                        if let exists = record.temporaryExists { Text("Temporary file: \(exists ? "exists" : "missing") · \(ByteCountFormatter.string(fromByteCount: Int64(record.temporaryBytes ?? 0), countStyle: .file))") }
                        if let target = record.targetPath { Text("Target: \(target)") }
                        if let error = record.error { Text("Error: \(error)") }
                        Text("Retry count: \(record.retryCount)")
                    }.font(.caption).textSelection(.enabled)
                }
            }
            Section("Storage") {
                LabeledContent("Jobs", value: "\(model.storageDiagnostics.currentJobs)")
                LabeledContent("Legacy Imports", value: "\(model.storageDiagnostics.legacyImports)")
                LabeledContent("Legacy Bundles", value: "\(model.storageDiagnostics.legacyBundles)")
                LabeledContent("Active Recordings", value: "\(model.storageDiagnostics.activeRecordings)")
                ForEach(model.storageDiagnostics.roots) { root in
                    VStack(alignment: .leading) {
                        Text(root.isCurrent ? "Current root" : "Discovered previous root").font(.headline)
                        Text(root.path).font(.caption).textSelection(.enabled)
                    }
                }
            }
            Section("Library") {
                LabeledContent("Indexed sources", value: "\(model.library.count)")
                LabeledContent("Previous items", value: "\(model.legacyLibrary.count)")
                if let report = model.lastIndexReport {
                    LabeledContent("Malformed", value: "\(report.malformedEntries)")
                    LabeledContent("Orphaned", value: "\(report.orphanEntries)")
                }
                Button("Rebuild Library Index") { Task { await model.rebuildLibraryIndex() } }
                Button("Retry Pending Share Imports") { Task { await model.consumePendingImports() } }.disabled(model.pendingCount == 0)
            }
            Section("Preferences") {
                LabeledContent("Default language", value: model.preferences.preferences.defaultLanguage)
                LabeledContent("Default mode", value: model.preferences.preferences.defaultPreset.title)
                LabeledContent("Auto-transcribe", value: model.preferences.preferences.autoTranscribeRecordings ? "On" : "Off")
                LabeledContent("Screen awake", value: model.preferences.preferences.keepScreenAwakeWhileTranscribing ? "On" : "Off")
            }
            Section("Transcription") {
                LabeledContent("Fast", value: "Apple Speech · Included")
                LabeledContent("Accurate", value: accurateAvailabilityShort(transcription.availability(for: .accurate)))
                LabeledContent("Academic", value: "Apple Dictation · Experimental")
            }
            Section("Whisper Diagnostics") {
                LabeledContent("Upstream", value: "v1.9.4 · 927cfce3")
                LabeledContent("Framework", value: "Metal · Core ML disabled")
                LabeledContent("Small model", value: transcription.whisperModels.first(where: { $0.model.id == .smallEnglish })?.installed == true ? "Verified" : "Missing")
                LabeledContent("Silero VAD", value: transcription.whisperVADModel?.installed == true ? "Verified" : "Missing")
                Button("Test Whisper Model") { Task { await transcription.testWhisperModel(.smallEnglish) } }
                    .disabled(transcription.isTestingWhisperModel || transcription.whisperModels.first(where: { $0.model.id == .smallEnglish })?.installed != true)
                if transcription.isTestingWhisperModel { ProgressView() }
                if let status = transcription.whisperModelTestStatus {
                    Text(status).font(.caption).textSelection(.enabled)
                }
                if !transcription.whisperModelTestLogs.isEmpty {
                    DisclosureGroup("Latest whisper.cpp log") {
                        ForEach(Array(transcription.whisperModelTestLogs.suffix(20).enumerated()), id: \.offset) { _, entry in
                            Text("[\(entry.level.rawValue)] \(entry.message)")
                                .font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .task { await model.refresh(); await transcription.refreshWhisperModels() }
    }
    private var microphonePermission: String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: "Granted"
        case .denied: "Denied"
        case .undetermined: "Not requested"
        @unknown default: "Unknown"
        }
    }
}

private struct ContextEditor: View {
    @ObservedObject var store: PreferencesStore
    @State var context: SavedContext
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form {
            Section("Context") {
                TextField("Name", text: $context.name)
                TextField("Professor", text: Binding(get: { context.professor ?? "" }, set: { context.professor = $0.nilIfBlank }))
                TextField("Default title prefix", text: Binding(get: { context.titlePrefix ?? "" }, set: { context.titlePrefix = $0.nilIfBlank }))
            }
            Section("Defaults") {
                Picker("Language", selection: $context.language) { Text("English").tag("en-US"); Text("Italian").tag("it-IT") }
                Picker("Mode", selection: $context.preferredMode) {
                    Text("Fast — Recommended").tag(TranscriptionMode.fast)
                    Text("Accurate").tag(TranscriptionMode.whisperSmall)
                    Text("Academic — Experimental").tag(TranscriptionMode.academic)
                }
                Picker("Vocabulary", selection: $context.vocabularyProfileID) { ForEach(VocabularyProfile.builtIns) { Text($0.name).tag($0.id) } }
            }
        }.navigationTitle(context.name)
            .toolbar { Button("Save") { if context.name.nilIfBlank != nil { store.upsert(context); dismiss() } } }
    }
}

private struct ExportLocation: Identifiable { let url: URL; var id: URL { url } }

private extension View {
    func formCard(_ title: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 12) { Label(title, systemImage: icon).font(.headline); self }
            .padding(18).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}
private extension String { var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self } }
private func clock(_ milliseconds: Int) -> String { let s = max(0, milliseconds / 1_000); return String(format: "%02d:%02d:%02d", s / 3_600, (s % 3_600) / 60, s % 60) }
private func runProductTitle(_ run: RunMetadata) -> String {
    if let preset = TranscriptionPreset.inferred(from: run.configuration) { return preset.title }
    if run.configuration.mode == TranscriptionMode.whisperSmall.rawValue { return "Whisper Small · Experimental" }
    if run.configuration.mode == TranscriptionMode.whisperMedium.rawValue { return "Whisper Medium · Experimental" }
    return TranscriptionMode(rawValue: run.configuration.mode)?.title ?? run.configuration.mode.capitalized
}
private func runTechnicalTitle(_ run: RunMetadata) -> String {
    switch TranscriptionPreset.inferred(from: run.configuration) {
    case .fast: "Apple Speech"
    case .accurate: "Whisper Small"
    case .academic: "Apple Dictation"
    case nil: run.engine.id
    }
}
private func libraryRunTitle(_ run: LibraryRunSummary) -> String {
    if let raw = run.presetID, let preset = TranscriptionPreset(rawValue: raw) { return preset.title }
    return TranscriptionMode(rawValue: run.mode)?.title ?? run.mode.capitalized
}
private func presetMenuTitle(_ preset: TranscriptionPreset) -> String {
    switch preset {
    case .fast: "Fast — Recommended"
    case .accurate: "Accurate — Whisper Small (English only)"
    case .academic: "Academic — Experimental"
    }
}
private func accurateAvailabilityText(_ availability: TranscriptionPresetAvailability) -> String {
    switch availability {
    case .available: "Accurate is ready."
    case .needsWhisperModel: "Accurate needs the verified Whisper Small model."
    case .needsVADModel: "Accurate needs the verified Silero VAD model."
    }
}
private func accurateAvailabilityShort(_ availability: TranscriptionPresetAvailability) -> String {
    switch availability {
    case .available: "Whisper Small · Ready"
    case .needsWhisperModel: "Needs Whisper Model"
    case .needsVADModel: "Needs VAD Model"
    }
}
@MainActor private func experimentalWhisperOptions(_ model: LabViewModel) -> WhisperOptions {
    WhisperOptions(
        modelID: .smallEnglish, backend: model.whisperBackend,
        useVocabularyPrompt: model.whisperUseVocabularyPrompt,
        flashAttention: model.whisperFlashAttention,
        carryPreviousContext: model.whisperCarryPreviousContext,
        vadEnabled: model.whisperVADEnabled,
        maxTextContext: model.whisperMaxTextContext
    )
}
private func durationLabel(_ milliseconds: Int) -> String { guard milliseconds > 0 else { return "Duration unavailable" }; let m = milliseconds / 60_000; return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(max(1, m))m" }
private func originLabel(_ raw: String) -> String { ManagedSourceOrigin(rawValue: raw)?.title ?? raw.replacingOccurrences(of: "_", with: " ").capitalized }
private func intakeTitle(_ stage: IntakeStage) -> String { stage.rawValue.replacingOccurrences(of: "_", with: " ").capitalized }
private func createdLabel(_ raw: String) -> String? { guard let date = RFC3339.date(from: raw) else { return nil }; return date.formatted(date: .abbreviated, time: .omitted) }
private func intakeAge(_ record: IntakeRecord) -> String { guard let date = RFC3339.date(from: record.stageChangedAt) else { return "Unknown" }; return Duration.seconds(max(0, Date().timeIntervalSince(date))).formatted(.time(pattern: .minuteSecond)) }
private func recordingHealthTitle(_ value: RecordingHealthStatus) -> String {
    switch value { case .healthy: "Recording safely"; case .warning: "Needs attention"; case .critical: "Recording at risk" }
}
private func recordingHealthIcon(_ value: RecordingHealthStatus) -> String {
    switch value { case .healthy: "checkmark.shield.fill"; case .warning: "exclamationmark.triangle.fill"; case .critical: "exclamationmark.octagon.fill" }
}
private func recordingHealthColor(_ value: RecordingHealthStatus) -> Color {
    switch value { case .healthy: .green; case .warning: .orange; case .critical: .red }
}
