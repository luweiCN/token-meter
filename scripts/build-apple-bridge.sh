#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
OUTPUT_DIR="$ROOT_DIR/build/apple"
mkdir -p "$OUTPUT_DIR"
WORK_DIR=$(mktemp -d "$OUTPUT_DIR/bridge.XXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT

build_archive() {
  local sdk="$1" arch="$2" target="$3" library="$4"
  local clang sdk_path
  clang=$(xcrun --sdk "$sdk" --find clang)
  sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
  env GOOS=ios GOARCH="$arch" CGO_ENABLED=1 CC="$clang" \
    CGO_CFLAGS="-target $target -isysroot $sdk_path" \
    CGO_LDFLAGS="-target $target -isysroot $sdk_path" \
    go build -trimpath -buildmode=c-archive -o "$library" ./Apple/Bridge
}

build_archive iphoneos arm64 arm64-apple-ios17.0 "$WORK_DIR/ios/libTokenMeterBridge.a"
build_archive iphonesimulator arm64 arm64-apple-ios17.0-simulator "$WORK_DIR/sim-arm64/libTokenMeterBridge.a"
build_archive iphonesimulator amd64 x86_64-apple-ios17.0-simulator "$WORK_DIR/sim-x64/libTokenMeterBridge.a"

mkdir "$WORK_DIR/sim"
lipo -create "$WORK_DIR/sim-arm64/libTokenMeterBridge.a" "$WORK_DIR/sim-x64/libTokenMeterBridge.a" \
  -output "$WORK_DIR/sim/libTokenMeterBridge.a"
xcodebuild -create-xcframework \
  -library "$WORK_DIR/ios/libTokenMeterBridge.a" -headers "$ROOT_DIR/Apple/Bridge/include" \
  -library "$WORK_DIR/sim/libTokenMeterBridge.a" -headers "$ROOT_DIR/Apple/Bridge/include" \
  -output "$WORK_DIR/TokenMeterBridge.xcframework"
rm -rf "$OUTPUT_DIR/TokenMeterBridge.xcframework"
mv "$WORK_DIR/TokenMeterBridge.xcframework" "$OUTPUT_DIR/TokenMeterBridge.xcframework"
