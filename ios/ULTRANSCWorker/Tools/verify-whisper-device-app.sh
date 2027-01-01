#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
    echo "usage: $0 /path/to/ULTRANSCWorker.app" >&2
    exit 64
fi

APP_PATH=$1
APP_INFO="$APP_PATH/Info.plist"

fail() {
    echo "Phase 4 packaging verification failed: $*" >&2
    exit 1
}

[ -d "$APP_PATH" ] || fail "app bundle does not exist: $APP_PATH"
[ -f "$APP_INFO" ] || fail "app Info.plist is missing"

EXECUTABLE_NAME=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_INFO")
APP_EXECUTABLE="$APP_PATH/$EXECUTABLE_NAME"
FRAMEWORK_EXECUTABLE="$APP_PATH/Frameworks/whisper.framework/whisper"

[ -f "$APP_EXECUTABLE" ] || fail "app executable is missing: $APP_EXECUTABLE"
[ -f "$FRAMEWORK_EXECUTABLE" ] || fail "embedded whisper framework is missing: $FRAMEWORK_EXECUTABLE"

otool -L "$APP_EXECUTABLE" | grep -Fq '@rpath/whisper.framework/whisper' \
    || fail "app executable does not reference @rpath/whisper.framework/whisper"

otool -l "$APP_EXECUTABLE" | awk '
    $1 == "cmd" && $2 == "LC_RPATH" { in_rpath = 1; next }
    in_rpath && $1 == "path" && $2 == "@executable_path/Frameworks" { found = 1 }
    in_rpath && $1 == "cmd" { in_rpath = 0 }
    END { exit(found ? 0 : 1) }
' || fail "app executable lacks LC_RPATH @executable_path/Frameworks"

ARCHS=$(lipo -archs "$FRAMEWORK_EXECUTABLE")
echo "$ARCHS" | tr ' ' '\n' | grep -Fxq arm64 \
    || fail "embedded whisper framework does not contain arm64: $ARCHS"
echo "$ARCHS" | grep -Eq '(^| )(x86_64|i386)($| )' \
    && fail "embedded device framework contains a simulator architecture: $ARCHS"

otool -L "$FRAMEWORK_EXECUTABLE" | grep -Fq '/CoreML.framework/' \
    && fail "production Whisper framework unexpectedly links CoreML.framework"
strings -a "$FRAMEWORK_EXECUTABLE" | grep -Fq -- '-encoder.mlmodelc' \
    && fail "production Whisper framework still probes for a Core ML encoder"
otool -L "$FRAMEWORK_EXECUTABLE" | grep -Fq '/Metal.framework/' \
    || fail "production Whisper framework does not link Metal.framework"

if codesign -d "$APP_PATH" >/dev/null 2>&1; then
    codesign --verify --deep --strict "$APP_PATH" \
        || fail "app or an embedded component has an invalid signature"
    codesign --verify --strict "$APP_PATH/Frameworks/whisper.framework" \
        || fail "embedded whisper framework signature is invalid"

    APP_TEAM=$(codesign -dvv "$APP_PATH" 2>&1 | awk -F= '$1 == "TeamIdentifier" { print $2; exit }')
    FRAMEWORK_TEAM=$(codesign -dvv "$APP_PATH/Frameworks/whisper.framework" 2>&1 | awk -F= '$1 == "TeamIdentifier" { print $2; exit }')
    [ -n "$APP_TEAM" ] || fail "signed app has no TeamIdentifier"
    [ "$APP_TEAM" = "$FRAMEWORK_TEAM" ] \
        || fail "app and framework TeamIdentifier differ ($APP_TEAM vs $FRAMEWORK_TEAM)"
    echo "Signing: valid, TeamIdentifier=$APP_TEAM"
else
    echo "Signing: app is unsigned; signature consistency check skipped"
fi

echo "Reference: @rpath/whisper.framework/whisper"
echo "Runpath: @executable_path/Frameworks"
echo "Embedded framework: $FRAMEWORK_EXECUTABLE"
echo "Framework architectures: $ARCHS"
echo "Backend build: Metal enabled, Core ML disabled"
echo "Phase 4 packaging verification passed"
