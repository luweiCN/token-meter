#!/usr/bin/env bash
# DMG 用于首次安装，ZIP 保持应用内更新协议；两个入口消费同一份已构建应用。
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${1:-$ROOT_DIR/build/TokenMeter.app}"
OUTPUT_DIR="${2:-$ROOT_DIR/build/release}"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist")
APP_BINARY="$APP_DIR/Contents/MacOS/TokenMeterApp"
case "$(lipo -archs "$APP_BINARY")" in
  arm64) ARCH=arm64 ;;
  x86_64) ARCH=x64 ;;
  *) echo 'Unsupported application architecture' >&2; exit 1 ;;
esac
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Invalid application version' >&2; exit 1; }
codesign --verify --deep --strict "$APP_DIR"
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
NAME="TokenMeter-$VERSION-$ARCH"
for suffix in zip zip.sha256 dmg dmg.sha256; do
  if [ -e "$OUTPUT_DIR/$NAME.$suffix" ]; then
    echo "Refusing to overwrite $OUTPUT_DIR/$NAME.$suffix" >&2
    exit 1
  fi
done
STAGING_DIR=$(mktemp -d "${TMPDIR:-/tmp}/tokenmeter-package.XXXXXX")
trap 'rm -rf "$STAGING_DIR"' EXIT
ditto "$APP_DIR" "$STAGING_DIR/TokenMeter.app"
ln -s /Applications "$STAGING_DIR/Applications"
ditto -c -k --keepParent "$APP_DIR" "$OUTPUT_DIR/$NAME.zip"
hdiutil create -volname TokenMeter -fs HFS+ -srcfolder "$STAGING_DIR" -format UDZO "$OUTPUT_DIR/$NAME.dmg"
hdiutil verify "$OUTPUT_DIR/$NAME.dmg"
(
  cd "$OUTPUT_DIR"
  shasum -a 256 "$NAME.zip" > "$NAME.zip.sha256"
  shasum -a 256 "$NAME.dmg" > "$NAME.dmg.sha256"
)
echo "$OUTPUT_DIR"
