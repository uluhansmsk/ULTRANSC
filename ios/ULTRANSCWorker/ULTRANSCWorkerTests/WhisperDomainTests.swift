import Foundation
import Testing
@testable import ULTRANSCContract

struct WhisperDomainTests {
    @Test func productionBackendChoicesExcludeUncompiledCoreML() {
        #expect(WhisperBackend.availableExperimentalCases == [.metal, .cpuDiagnostic])
        #expect(!WhisperBackend.availableExperimentalCases.contains(.metalCoreML))
    }
    @Test func pinnedModelManifestIsStable() {
        let small = WhisperModel.smallEnglish
        #expect(small.filename == "ggml-small.en.bin")
        #expect(small.expectedBytes == 487_614_201)
        #expect(small.sha256.count == 64)
        #expect(small.coreMLEncoderDirectoryName == "ggml-small.en-encoder.mlmodelc")
        #expect(WhisperModel.mediumEnglish.expectedBytes == 1_533_774_781)
        #expect(WhisperVADModel.sileroV620.filename == "ggml-silero-v6.2.0.bin")
        #expect(WhisperVADModel.sileroV620.expectedBytes == 885_098)
        #expect(WhisperVADModel.sileroV620.sha256 == "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987")
    }

    @Test func nativeCentisecondSegmentsMapWithoutInventingTiming() {
        let output = WhisperSegmentAdapter.timedText([
            WhisperNativeSegment(startCentiseconds: 0, endCentiseconds: 125, text: " Coulomb law"),
            WhisperNativeSegment(startCentiseconds: 125, endCentiseconds: 372, text: " electric potential"),
        ])
        #expect(output[0].startSeconds == 0)
        #expect(output[0].endSeconds == 1.25)
        #expect(output[1].startSeconds == 1.25)
        #expect(output[1].endSeconds == 3.72)
    }

    @Test func whisperAudioContractRejectsInvalidPCM() {
        #expect(WhisperAudioContract.validationError(samples: [0, 0.5], sampleRate: 16_000, channels: 1) == nil)
        #expect(WhisperAudioContract.validationError(samples: [], sampleRate: 16_000, channels: 1) != nil)
        #expect(WhisperAudioContract.validationError(samples: [.nan], sampleRate: 16_000, channels: 1) != nil)
        #expect(WhisperAudioContract.validationError(samples: [.infinity], sampleRate: 16_000, channels: 1) != nil)
        #expect(WhisperAudioContract.validationError(samples: [0], sampleRate: 44_100, channels: 1) != nil)
        #expect(WhisperAudioContract.validationError(samples: [0], sampleRate: 16_000, channels: 2) != nil)
    }

    @Test func runtimeLogUsesUnknownWhenPositiveBackendEvidenceIsAbsent() {
        #expect(WhisperRuntimeLog.metalCompiled(systemInfo: "WHISPER : COREML = 1 | Metal : EMBED_LIBRARY = 1 |"))
        #expect(WhisperRuntimeLog.metalActive(in: ["whisper_init_state: using Metal backend"]) == true)
        #expect(WhisperRuntimeLog.metalActive(in: ["Metal = 1"]) == nil)
        #expect(WhisperRuntimeLog.coreMLLoaded(in: ["whisper_init_state: Core ML model loaded"]))
        #expect(!WhisperRuntimeLog.coreMLLoaded(in: ["Core ML fallback allowed"]))
    }

    @Test func cpuDiagnosticNeverRequestsGPUOrFlashAttention() {
        let options = WhisperOptions(
            modelID: .smallEnglish, backend: .cpuDiagnostic,
            useVocabularyPrompt: false, flashAttention: true
        )
        #expect(!options.backend.requestsGPU)
        #expect(!options.flashAttention)
    }

    @Test func whisperConfigurationIsRecordedOutsideCanonicalResult() throws {
        let request = TranscriptionRequest(
            language: "en-US", mode: .whisperMedium, academic: nil,
            vocabulary: ["electric potential"],
            whisper: WhisperOptions(
                modelID: .mediumEnglish, backend: .metalCoreML,
                useVocabularyPrompt: true, carryPreviousContext: false,
                vadEnabled: true, maxTextContext: 224
            )
        )
        let record = EngineConfigurationRecord(request: request)
        #expect(record.mode == "whisper-medium")
        #expect(record.whisperModelID == "medium.en")
        #expect(record.whisperBackend == "metal-coreml")
        #expect(record.whisperVocabularyPrompt == true)
        #expect(record.whisperCarryPreviousContext == false)
        #expect(record.whisperVAD == true)
        #expect(record.whisperVADModelID == "silero-v6.2.0")
        #expect(record.whisperMaxTextContext == 224)
        #expect(record.whisperExperimentID == "W3")
        #expect(record.whisperInitialPromptPresent == true)
    }

    @Test func contextAndVADMatrixMapsDirectlyToWhisperFlags() {
        let configurations = [
            (true, false, "W0", false),
            (false, false, "W1", true),
            (true, true, "W2", false),
            (false, true, "W3", true),
        ]
        for (carry, vad, experiment, noContext) in configurations {
            let options = WhisperOptions(
                modelID: .smallEnglish, backend: .metal,
                useVocabularyPrompt: false, carryPreviousContext: carry,
                vadEnabled: vad
            )
            #expect(options.experimentID == experiment)
            #expect(options.noContext == noContext)
            #expect(options.vadEnabled == vad)
        }
    }

    @Test func productPresetsMapToStableEnginesAndAccurateIsExactW3() {
        #expect(TranscriptionPreset.fast.mode == .fast)
        #expect(TranscriptionPreset.academic.mode == .academic)
        #expect(TranscriptionPreset.accurate.mode == .whisperSmall)
        let accurate = WhisperOptions.accurate
        #expect(accurate.modelID == .smallEnglish)
        #expect(accurate.backend == .metal)
        #expect(accurate.backend.requestsGPU)
        #expect(accurate.flashAttention)
        #expect(accurate.noContext)
        #expect(accurate.vadEnabled)
        #expect(accurate.experimentID == "W3")
        #expect(!accurate.useVocabularyPrompt)
        #expect(accurate.maxTextContext == nil)

        let request = TranscriptionRequest(
            language: "en-US", mode: .whisperSmall, academic: nil,
            vocabulary: [], whisper: accurate, presetID: TranscriptionPreset.accurate.rawValue
        )
        let record = EngineConfigurationRecord(request: request)
        #expect(record.presetID == "accurate")
        #expect(TranscriptionPreset.inferred(from: record) == .accurate)
    }

    @Test func historicalExactW3IsAccurateButEngineLabVariantsAreNot() {
        let w3 = EngineConfigurationRecord(request: TranscriptionRequest(
            language: "en-US", mode: .whisperSmall, academic: nil, vocabulary: [],
            whisper: .accurate
        ))
        #expect(TranscriptionPreset.inferred(from: w3) == .accurate)
        let w1 = EngineConfigurationRecord(request: TranscriptionRequest(
            language: "en-US", mode: .whisperSmall, academic: nil, vocabulary: [],
            whisper: WhisperOptions(
                modelID: .smallEnglish, backend: .metal, useVocabularyPrompt: false,
                flashAttention: true, carryPreviousContext: false, vadEnabled: false
            )
        ))
        #expect(TranscriptionPreset.inferred(from: w1) == nil)
    }

    @Test func missingAndInvalidVADModelsAreNeverReportedInstalled() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WhisperModelStore(root: root)
        var preflight = try await store.vadPreflight()
        #expect(!preflight.exists)
        #expect(!(await store.vadStatus()).installed)

        try Data("not a vad model".utf8).write(to: await store.vadModelLocation())
        preflight = try await store.vadPreflight()
        #expect(preflight.exists)
        #expect(preflight.actualBytes != WhisperVADModel.sileroV620.expectedBytes)
        #expect(!preflight.isVerified)
        #expect(!(await store.vadStatus()).installed)
    }

    @Test func repetitionDetectorFlagsRunawayPhraseWithoutChangingText() throws {
        let repeated = (0..<100).map {
            TranscriptSegment(index: $0, startMs: $0 * 1_000, endMs: ($0 + 1) * 1_000, text: $0.isMultiple(of: 2) ? "point A squared." : "POINT A SQUARED!", confidence: nil)
        }
        let quality = TranscriptQualityAnalyzer.analyze(runID: "run", jobID: "job", segments: repeated)
        #expect(quality.repetitionWarning)
        #expect(quality.dominantNGram == "point a squared")
        #expect(quality.dominantNGramCount == 100)
        #expect(quality.estimatedWordFraction == 1)
        #expect(quality.maxIdenticalSegmentRun == 100)
        #expect(repeated.first?.text == "point A squared.")
    }

    @Test func repetitionDetectorDoesNotFlagOrdinaryLectureRepetition() {
        let text = [
            "The electric field is zero.",
            "The electric potential is constant.",
            "The field is zero at this point.",
            "Now consider a positive point charge.",
            "The potential changes with distance.",
        ]
        let segments = text.enumerated().map {
            TranscriptSegment(index: $0.offset, startMs: $0.offset * 1_000, endMs: ($0.offset + 1) * 1_000, text: $0.element, confidence: nil)
        }
        let quality = TranscriptQualityAnalyzer.analyze(runID: "run", jobID: "job", segments: segments)
        #expect(!quality.repetitionWarning)
        #expect(quality.maxIdenticalSegmentRun == 1)
    }

    @Test func repetitionDetectorDoesNotFlagDistributedTopicalPhraseAtW3Scale() {
        var segments: [TranscriptSegment] = []
        var index = 0
        for block in 0..<57 {
            for offset in 0..<20 {
                let text = offset == 0
                    ? "The electric field changes region\(block) coordinate\(index) boundary\(block) measurement\(index) direction\(block)."
                    : "analysis\(block) charge\(offset) coordinate\(index) potential\(block) energy\(offset) boundary\(index) condition\(block) vector\(offset) magnitude\(index) lecture\(block)."
                segments.append(TranscriptSegment(
                    index: index, startMs: index * 1_000, endMs: (index + 1) * 1_000,
                    text: text, confidence: nil
                ))
                index += 1
            }
        }
        let quality = TranscriptQualityAnalyzer.analyze(runID: "w3", jobID: "physics", segments: segments)
        #expect(quality.totalWordCount > 10_000)
        #expect(quality.dominantNGramCount >= 57)
        #expect(quality.estimatedWordFraction < 0.03)
        #expect(!quality.repetitionWarning)
    }

    @Test func repetitionDetectorFlagsContiguousW0StyleBurst() {
        var segments = (0..<80).map {
            TranscriptSegment(
                index: $0, startMs: $0 * 1_000, endMs: ($0 + 1) * 1_000,
                text: "A squared and we have a point.", confidence: nil
            )
        }
        segments += (80..<180).map {
            TranscriptSegment(
                index: $0, startMs: $0 * 1_000, endMs: ($0 + 1) * 1_000,
                text: "The lecturer continues with boundary conditions number \($0).", confidence: nil
            )
        }
        let quality = TranscriptQualityAnalyzer.analyze(runID: "w0", jobID: "physics", segments: segments)
        #expect(quality.repetitionWarning)
        #expect(quality.dominantNGramCount >= 80)
    }

    @Test func qualitySidecarRoundTripsUnicodeAndStableKeys() throws {
        let segments = [TranscriptSegment(index: 0, startMs: 0, endMs: 2_000, text: "Jacobian in ℝ³", confidence: nil)]
        let quality = TranscriptQualityAnalyzer.analyze(runID: "run", jobID: "job", segments: segments)
        let data = try JSONEncoder().encode(quality)
        let decoded = try JSONDecoder().decode(TranscriptQualityDocument.self, from: data)
        #expect(decoded == quality)
        #expect(decoded.version == TranscriptQualityDocument.currentVersion)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let schema = object?["schema"] as? String
        let warning = object?["repetition_warning"] as? Bool
        #expect(schema == "ultransc.transcript-quality")
        #expect(warning == false)
    }

    @Test func phase41RuntimeMetadataStillDecodesWithoutPhase42Fields() throws {
        let json = """
        {
          "model_id":"small.en",
          "model_bytes":487614201,
          "model_sha256":"c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d",
          "quantization":"f16",
          "requested_backend":"metal",
          "metal_compiled":true,
          "metal_active":true,
          "coreml_requested":false,
          "coreml_loaded":false,
          "build_configuration":"release"
        }
        """
        let runtime = try JSONDecoder().decode(EngineRuntimeDetails.self, from: Data(json.utf8))
        #expect(runtime.noContext == nil)
        #expect(runtime.vadEnabled == nil)
        #expect(runtime.vadParameters == nil)
    }

    @Test func multipleEnginesRetainSameJobAndUniqueRuns() throws {
        let jobID = try UUIDv7.generate(now: Date(timeIntervalSince1970: 1_700_000_000))
        let first = try UUIDv7.generate(now: Date(timeIntervalSince1970: 1_700_000_001))
        let second = try UUIDv7.generate(now: Date(timeIntervalSince1970: 1_700_000_002))
        #expect(first != second)
        #expect(jobID != first)
    }

    @Test func modelStoreDoesNotTreatPartialFilesAsInstalled() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WhisperModelStore(root: root)
        let states = await store.statuses()
        #expect(states.count == 2)
        #expect(states.allSatisfy { !$0.installed })
        await #expect(throws: Error.self) { try await store.installedModelURL(for: .smallEnglish) }
        let preflight = try await store.preflight(for: .smallEnglish)
        #expect(!preflight.exists)
        #expect(preflight.hashStatus == .notChecked)
    }

    @Test func whisperFailureSidecarRetainsStageAndDoesNotPretendResultExists() throws {
        let details = WhisperFailureDetails(
            stage: .whisperContextInit, message: "context returned null", returnCode: nil,
            modelPath: "/Application Support/ggml-small.en.bin", modelExists: true,
            modelBytes: WhisperModel.smallEnglish.expectedBytes,
            expectedModelBytes: WhisperModel.smallEnglish.expectedBytes,
            modelHashStatus: .verified, requestedBackend: "metal",
            metalRequested: true, coreMLRequested: false, flashAttention: true,
            audioSampleCount: 160_000, audioSampleRate: 16_000,
            audioChannels: 1, audioSamplesFinite: true, sourceDurationMs: 10_000,
            language: "en-US", contextInitialized: false, stateInitialized: false,
            stages: [WhisperStageEvent(stage: .whisperContextInit, at: "2026-10-05T12:00:00Z")],
            logs: [WhisperLogEntry(level: .error, message: "load failed")]
        )
        let document = WhisperFailureDocument(
            runID: "0199d2be-4e00-7000-8000-000000000001",
            jobID: "0199d2be-4e00-7000-8000-000000000002",
            modelID: "small.en", details: details
        )
        let data = try JSONEncoder().encode(document)
        let decoded = try JSONDecoder().decode(WhisperFailureDocument.self, from: data)
        #expect(decoded.details.stage == .whisperContextInit)
        #expect(decoded.details.contextInitialized == false)
        #expect(decoded.details.logs.first?.level == .error)
    }
}
