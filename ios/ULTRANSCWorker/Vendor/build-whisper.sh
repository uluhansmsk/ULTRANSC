#!/bin/sh
set -eu

VERSION="v1.9.4"
REVISION="927cfce34f31707e17f2bff35c349632fb9e2c3a"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SOURCE_DIR="$SCRIPT_DIR/whisper.cpp"

if [ ! -d "$SOURCE_DIR/.git" ]; then
    git clone https://github.com/ggml-org/whisper.cpp.git "$SOURCE_DIR"
fi
git -C "$SOURCE_DIR" fetch --tags origin
git -C "$SOURCE_DIR" checkout --detach "$REVISION"
test "$(git -C "$SOURCE_DIR" rev-parse HEAD)" = "$REVISION"
test "$(git -C "$SOURCE_DIR" describe --tags --exact-match)" = "$VERSION"

PATCH_FILE="$SCRIPT_DIR/metal-only-xcframework.patch"
PATCHED_BUILD_SCRIPT="$SOURCE_DIR/build-xcframework-ultransc.sh"
cp "$SOURCE_DIR/build-xcframework.sh" "$PATCHED_BUILD_SCRIPT"
patch -d "$SOURCE_DIR" -p1 < "$PATCH_FILE"
(cd "$SOURCE_DIR" && ./build-xcframework-ultransc.sh)
rm -rf "$SCRIPT_DIR/Frameworks/whisper.xcframework"
xcodebuild -create-xcframework \
    -framework "$SOURCE_DIR/build-ios-device/framework/whisper.framework" \
    -debug-symbols "$SOURCE_DIR/build-ios-device/dSYMs/whisper.dSYM" \
    -framework "$SOURCE_DIR/build-ios-sim/framework/whisper.framework" \
    -debug-symbols "$SOURCE_DIR/build-ios-sim/dSYMs/whisper.dSYM" \
    -output "$SCRIPT_DIR/Frameworks/whisper.xcframework"

DEVICE_BINARY="$SCRIPT_DIR/Frameworks/whisper.xcframework/ios-arm64/whisper.framework/whisper"
if otool -L "$DEVICE_BINARY" | grep -q 'CoreML.framework'; then
    echo "error: production Whisper framework still links CoreML" >&2
    exit 1
fi
if nm -gU "$DEVICE_BINARY" | grep -q 'whisper_coreml'; then
    echo "error: production Whisper framework still contains Core ML symbols" >&2
    exit 1
fi
if ! otool -L "$DEVICE_BINARY" | grep -q 'Metal.framework'; then
    echo "error: production Whisper framework does not link Metal" >&2
    exit 1
fi
