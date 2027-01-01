# Phase 4 — whisper.cpp Engine Lab

## Pin and build

- Upstream: `ggml-org/whisper.cpp`
- Tag: `v1.9.4`
- Source commit: `927cfce34f31707e17f2bff35c349632fb9e2c3a`
- Framework build: upstream `build-xcframework.sh`
- iOS CMake flags include `GGML_METAL=ON`, embedded Metal libraries, Accelerate, and `WHISPER_COREML=ON` with fallback allowed.
- The checked-in `Vendor/Frameworks/whisper.xcframework` contains only iOS device and simulator slices.

Rebuild from a clean checkout with `Vendor/build-whisper.sh`. The script checks out the exact commit and refuses an unverified revision.

After changing the framework or Xcode packaging configuration, run `Tools/build-and-verify-device.sh`. It performs a clean device build and fails unless the application has the expected whisper dependency, `LC_RPATH @executable_path/Frameworks`, an embedded arm64 framework, and consistent signatures when the build is signed.

## Models

Models are not bundled. Diagnostics > Engine Lab imports official `ggml-small.en.bin` or `ggml-medium.en.bin` files and verifies exact byte size and SHA-256 before moving them into Application Support under `ULTRANSC/WhisperModels`.

Core ML is a separate experiment. A compiled encoder named `ggml-<model>-encoder.mlmodelc` must be adjacent to the ggml model. A run requested as Core ML fails unless both the asset is present and whisper.cpp logs that the Core ML model loaded. Upstream's current Core ML download/generation helper is marked unmaintained, so Phase 4 does not fabricate or auto-download an encoder.

## Runtime contract

Whisper decodes the managed source through AVFoundation to in-memory, mono, 16 kHz Float32 PCM. The original source is unchanged. whisper.cpp receives the complete audio buffer and uses its native long-form windowing.

Baseline parameters are greedy decoding, source language (BCP-47 reduced to its language subtag), translation off, segment timestamps on, context carried across windows, one inference worker, and up to eight CPU threads. Vocabulary terms can optionally be joined as an initial prompt for an explicitly marked experiment.

Native 10 ms timestamps map to `TimedText`, then pass through the same `SegmentNormalizer` used by Apple engines. `result.json` remains unchanged. Whisper model/backend/runtime verification is written only to `run.json`; raw native segments remain noncanonical diagnostics.

Metal and Core ML evidence is captured through whisper.cpp's supported log callback, not by scraping the Xcode console. Requested backend and compiled capability are recorded independently from observed runtime activation.

## Phase 4.1 runtime diagnostics

Whisper execution records explicit stages from model preflight through result publication. Failed Whisper runs retain `run.json` plus a noncanonical `failure.json`; they never publish a fake `result.json`. The failure sidecar includes model existence, size and hash state, requested backend, PCM properties, context/state initialization, whisper return code, and the latest structured `whisper_log_set` messages.

Metal is requested through `whisper_context_params.use_gpu`. A positive supported log-callback observation may record `metal_active: true`; absence of that text is recorded as unknown (`null`) and does not invalidate a successful transcription. CPU Diagnostic and the flash-attention switch exist only in Diagnostics for isolating runtime problems.

Use **Test Whisper Model** before audio inference. It verifies the managed model, calls `whisper_init_from_file_with_params_no_state`, creates a state with `whisper_init_state`, reports backend evidence, and frees both objects without decoding audio.
