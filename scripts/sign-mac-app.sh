#!/usr/bin/env bash
set -euo pipefail

app="${1:?specify a macOS application bundle}"
bin="$app/Contents/MacOS"
identifier=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")
identity="${TOKEN_METER_MAC_SIGNING_IDENTITY:--}"

if [[ "$identity" == - ]]; then
  codesign --force --sign - --identifier com.luwei.tokenmeter.node "$bin/token-meter"
fi
codesign --verify --strict "$bin/token-meter"
codesign --force --timestamp=none --sign "$identity" --identifier "$identifier.index" "$bin/TokenMeterIndex"
codesign --force --timestamp=none --sign "$identity" --identifier "$identifier" "$app"
codesign --verify --deep --strict "$app"
