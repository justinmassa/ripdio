#!/bin/bash
# Builds RIPdio for this Mac, signs it with the local "RIPdio Dev Signing" certificate, installs
# it in ~/Applications and relaunches it in the background.
#
# Why a certificate and not ad-hoc signing: macOS ties each Keychain secret to the app's
# signature. An ad-hoc signature changes on every rebuild, so each build counts as a new app and
# asks for the Mac's password again. A stable certificate keeps one identity across rebuilds, so
# "Always Allow" sticks. Create it once with scripts/make-local-signing-cert.sh; release builds
# use the Apple Developer ID certificate instead (docs/RELEASING.md).
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="RIPdio Dev Signing"
KC="$HOME/Library/Keychains/ripdio-signing.keychain-db"
PASSFILE="$HOME/.config/ripdio/signing-keychain-password"
[[ -f "$KC" && -f "$PASSFILE" ]] || { echo "Run scripts/make-local-signing-cert.sh first." >&2; exit 1; }
security unlock-keychain -p "$(cat "$PASSFILE")" "$KC"
# codesign finds a self-signed identity only by its fingerprint, not by name.
HASH=$(security find-identity -p codesigning "$KC" | grep -F "\"$NAME\"" | awk '{print $2; exit}')
[[ -n "$HASH" ]] || { echo "No \"$NAME\" identity in $KC" >&2; exit 1; }

xcodegen generate >/dev/null
xcodebuild -project RIPdio.xcodeproj -scheme RIPdio -configuration Debug -derivedDataPath build/dd \
  CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" ENABLE_DEBUG_DYLIB=NO build 2>&1 | grep -E "error:|BUILD SUCCEEDED"
APP=build/dd/Build/Products/Debug/RIPdio.app

# Re-sign inside out: nested code first, then the app. No hardened runtime here: its library
# validation requires an Apple Team ID, which a local certificate lacks. Release builds keep it.
sign() { codesign --force --timestamp=none --keychain "$KC" --sign "$HASH" "$1"; }
while IFS= read -r item; do sign "$item"; done < <(
  find "$APP/Contents" -depth \( -name "*.xpc" -o -name "*.app" -o -name "*.framework" -o -name "*.dylib" \) -print)
find "$APP/Contents/Frameworks" -type f -perm +111 -path "*/Versions/B/*" ! -name "*.plist" 2>/dev/null \
  | while IFS= read -r exe; do file "$exe" | grep -q Mach-O && sign "$exe"; done
sign "$APP"
codesign --verify --deep --strict "$APP"

osascript -e 'quit app "RIPdio"' 2>/dev/null || true
sleep 1
# Copying over an old install leaves stale files that break its signature: move the old copy
# to the Trash first (recoverable), then copy the new one in.
if [[ -d ~/Applications/RIPdio.app ]]; then
  osascript -e "tell application \"Finder\" to delete POSIX file \"$HOME/Applications/RIPdio.app\"" >/dev/null
fi
ditto "$APP" ~/Applications/RIPdio.app
codesign --verify --deep --strict ~/Applications/RIPdio.app
codesign -dr- ~/Applications/RIPdio.app 2>&1 | grep designated
open -g ~/Applications/RIPdio.app
