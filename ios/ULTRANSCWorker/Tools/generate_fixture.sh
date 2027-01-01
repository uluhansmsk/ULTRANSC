#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: generate_fixture.sh OUTPUT_DIRECTORY}"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

xcrun swiftc \
  "$ROOT/ULTRANSCWorker/Domain/ContractModels.swift" \
  "$ROOT/ULTRANSCWorker/Domain/ContractValidation.swift" \
  "$ROOT/ULTRANSCWorker/Domain/UUIDv7.swift" \
  "$ROOT/ULTRANSCWorker/Domain/SegmentNormalizer.swift" \
  "$ROOT/ULTRANSCWorker/Export/TranscriptRenderer.swift" \
  "$ROOT/Tools/FixtureGenerator/FixtureGenerator.swift" \
  -framework Security \
  -o "$BUILD_DIR/fixture-generator"

"$BUILD_DIR/fixture-generator" "$OUT"
