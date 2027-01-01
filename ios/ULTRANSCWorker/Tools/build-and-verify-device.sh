#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
DERIVED_DATA=${ULTRANSC_DERIVED_DATA:-/private/tmp/ULTRANSCPhase4DerivedData}
CONFIGURATION=${ULTRANSC_CONFIGURATION:-Release}

xcodebuild \
    -project "$PROJECT_DIR/ULTRANSCWorker.xcodeproj" \
    -scheme ULTRANSCWorker \
    -configuration "$CONFIGURATION" \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$DERIVED_DATA" \
    clean build

APP_PATH="$DERIVED_DATA/Build/Products/$CONFIGURATION-iphoneos/ULTRANSCWorker.app"
"$SCRIPT_DIR/verify-whisper-device-app.sh" "$APP_PATH"
