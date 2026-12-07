#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
args=(-s -w)
if [[ -n "${TOKEN_METER_CLI_VERSION:-}" ]]; then
  args+=(-X "main.version=$TOKEN_METER_CLI_VERSION")
fi
output="${1:?specify an output path}"
CGO_ENABLED=0 go build -trimpath -ldflags "${args[*]}" -o "$output" ./CLI

if [[ -n "${TOKEN_METER_MAC_SIGNING_IDENTITY:-}" && "${GOOS:-$(go env GOOS)}" == darwin ]]; then
  codesign --force --timestamp=none --sign "$TOKEN_METER_MAC_SIGNING_IDENTITY" \
    --identifier com.luwei.tokenmeter.node "$output"
fi
