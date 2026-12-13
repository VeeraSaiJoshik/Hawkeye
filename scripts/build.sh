#!/bin/bash
# Build dist/Hawkeye.app, ad-hoc signed by default like a local Xcode "Sign to Run Locally"
# build. An Apple Development signature without a provisioning profile is refused at launch
# ("Launchd job spawn failed", error 163) and shown as malware, so it is not the default.
# Override with SIGN_IDENTITY="Developer ID Application: ..." if you have one.
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${SIGN_IDENTITY:--}"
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
if [[ "$identity" == "-" ]]; then
  # An ad-hoc grant is tied to this exact build. Clear the stale entry so macOS asks again
  # instead of showing Hawkeye as allowed while the new build is not.
  tccutil reset Accessibility local.hawkeye.app >/dev/null 2>&1 || true
  tccutil reset ScreenCapture local.hawkeye.app >/dev/null 2>&1 || true
fi
echo "Built $PWD/dist/Hawkeye.app (signed: $identity)"
