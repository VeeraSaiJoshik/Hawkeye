#!/bin/bash
# Build dist/Hawkeye.app. Sign with a stable identity so macOS keeps the Accessibility
# grant across rebuilds (an ad-hoc signature changes every build and resets it).
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID/ && !/REVOKED/ {print $2; exit}')}"
identity="${identity:--}"
swift build -c release
bin="$(swift build -c release --show-bin-path)"
work="$(mktemp -d "$PWD/.build/hawkeye.XXXXXX")"
trap 'rm -rf "$work"' EXIT
app="$work/Hawkeye.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/Hawkeye.iconset" dist
cp "$bin/Hawkeye" "$app/Contents/MacOS/"
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$app/Contents/"
swift scripts/icon.swift "$work/Hawkeye.iconset"
iconutil -c icns "$work/Hawkeye.iconset" -o "$app/Contents/Resources/Hawkeye.icns"
codesign --force --sign "$identity" --timestamp=none "$app"
codesign --verify --strict "$app"
if [[ -e dist/Hawkeye.app ]]; then mv dist/Hawkeye.app "$work/previous.app"; fi
mv "$app" dist/
echo "Built $PWD/dist/Hawkeye.app (signed: $identity)"
