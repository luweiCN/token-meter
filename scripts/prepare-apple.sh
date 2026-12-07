#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
python3 scripts/generate-apple-palette.py
bash scripts/build-apple-bridge.sh
swift scripts/render-icon.swift Apple/App/Assets.xcassets/AppIcon.appiconset/TokenMeter.png --ios
xcodegen generate --spec Apple/project.yml
