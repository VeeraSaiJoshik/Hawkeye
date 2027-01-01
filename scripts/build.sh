#!/bin/bash
# Build Hawkeye.app, sign it, and install it in /Applications (override with INSTALL_DIR).
#
# macOS ties the Accessibility and Screen Recording grants to the app's signature. Signed with
# an Apple Development certificate, every build counts as the same app and the grants last.
# Ad-hoc signed (no certificate), every build counts as a new app and they must be given again.
# Override the choice with SIGN_IDENTITY=<certificate SHA-1, name, or "-" for ad-hoc>.
set -euo pipefail
cd "$(dirname "$0")/.."
install_dir="${INSTALL_DIR:-/Applications}"
installed="$install_dir/Hawkeye.app"
work="$(mkdir -p .build && mktemp -d "$PWD/.build/hawkeye.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# The first Apple Development certificate Apple has not revoked. macOS refuses to launch an app
# signed with a revoked one and reports it as malware, and `find-identity -v` can still list it
# as valid, so ask Apple (OCSP). Use the SHA-1: two certificates can share a name.
find_identity() {
  local hash
  for hash in $(security find-identity -v -p codesigning |
                awk '/"Apple Development:/ && !/CSSMERR/ {print $2}'); do
    security find-certificate -a -Z -p | awk -v h="$hash" '
      /^SHA-1 hash/ {match_ = ($3 == h)} /BEGIN CERT/ {body = 1}
      match_ && body {print} /END CERT/ {body = 0}' > "$work/cert.pem"
    if security verify-cert -c "$work/cert.pem" -p codeSign -R ocsp -R require >/dev/null 2>&1; then
      echo "$hash"
      return
    fi
  done
}
requirement() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^#* *designated => //p'; }

identity="${SIGN_IDENTITY:-$(find_identity)}"
if [[ -z "$identity" ]]; then
  # Never downgrade quietly: an ad-hoc build would throw away the lasting grants.
  echo "No usable Apple Development certificate (or Apple can't be reached to check it)." >&2
  echo "Add one in Xcode → Settings → Accounts → Manage Certificates, or run" >&2
  echo "SIGN_IDENTITY=- $0 for an ad-hoc build that needs its permissions again every time." >&2
  exit 1
fi

swift build -c release
bin="$(swift build -c release --show-bin-path)"
app="$work/Hawkeye.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/Hawkeye.iconset"
cp "$bin/Hawkeye" "$app/Contents/MacOS/"
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$app/Contents/"
# The desktop reader runs the same fixed script as the browser extension.
cp Extension/page.js "$app/Contents/Resources/page.js"
swift scripts/icon.swift "$work/Hawkeye.iconset"
iconutil -c icns "$work/Hawkeye.iconset" -o "$app/Contents/Resources/Hawkeye.icns"
codesign --force --sign "$identity" --timestamp=none "$app"
codesign --verify --strict "$app"

new="$(requirement "$app")"
old=""
if [[ -e "$installed" ]]; then old="$(requirement "$installed")"; fi
# A connected desktop app can quit when its private pipe closes. Leave its
# pipe holder running until that app exits, including during Hawkeye updates.
for pid in $(pgrep -x Hawkeye || true); do
  if [[ "$(ps -p "$pid" -o args= || true)" == "$installed/Contents/MacOS/Hawkeye" ]]; then
    kill "$pid" && sleep 0.5 || true
  fi
done
if [[ -e "$installed" ]]; then mv "$installed" "$work/previous.app"; fi
mv "$app" "$installed"
if [[ "$new" != "$old" ]]; then
  # The signer changed (or this is the first install). Clear entries that belong to the old
  # signature, so macOS asks again instead of showing Hawkeye as allowed while it is not.
  tccutil reset Accessibility local.hawkeye.app >/dev/null 2>&1 || true
  tccutil reset ScreenCapture local.hawkeye.app >/dev/null 2>&1 || true
  echo "New signature: grant Accessibility and Screen Recording once."
else
  echo "Same signature as before: permissions carry over."
fi
echo "Installed $installed (signed: $identity)"

# The Hawkeye Page Reader extension, loaded once from this folder with "Load unpacked", and the
# native messaging manifest that lets it start Hawkeye's helper. Chromium browsers look for the
# manifest in their own profile folder; only browsers that are installed get one.
support="$HOME/Library/Application Support"
extension="$support/Hawkeye/Extension"
mkdir -p "$extension"
rsync -a --delete Extension/ "$extension/"
host="local.hawkeye.page"
extension_id="janmmocoagebllgpfinbihecnjjpbeke"
for profile in "$support/Dia/User Data" "$support/Google/Chrome" "$support/Chromium"; do
  [[ -d "$profile" ]] || continue
  mkdir -p "$profile/NativeMessagingHosts"
  cat > "$profile/NativeMessagingHosts/$host.json" <<JSON
{
  "name": "$host",
  "description": "Hawkeye page reader helper",
  "path": "$installed/Contents/MacOS/Hawkeye",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://$extension_id/"]
}
JSON
done
echo "Page Reader extension: $extension (load it once with Load unpacked)"
