# Native dependencies

`Frameworks/whisper.xcframework` is built from official `ggml-org/whisper.cpp` tag `v1.9.4`, source commit `927cfce34f31707e17f2bff35c349632fb9e2c3a`.

The framework is not committed. Run `build-whisper.sh` to create it. The build script pins and verifies the revision, then applies the tracked `metal-only-xcframework.patch`. The production iOS framework enables Metal and deliberately compiles Core ML out: ordinary Accurate transcription must never probe for or require a sibling `*-encoder.mlmodelc` asset. Model weights are deliberately excluded from the application and repository.

whisper.cpp is MIT licensed; see `LICENSE-whisper.cpp`.
