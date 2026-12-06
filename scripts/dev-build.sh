#!/bin/bash
# Builds RIPdio for this Mac, signs it with the owner's Apple Development certificate (team
# 2MTQWDYRDQ), installs it in ~/Applications and relaunches it in the background.
#
# Why a team certificate: macOS ties each Keychain secret to the app that saved it. Ad-hoc and
# self-signed builds are identified by their exact build, so every rebuild asked for the Mac's
# password again. Builds signed by a developer team are identified by the team, so "Always
# Allow" sticks across rebuilds. Release builds use the Developer ID certificate
# (docs/RELEASING.md). Override the team with RIPDIO_TEAM=XXXXXXXXXX.
set -euo pipefail
cd "$(dirname "$0")/.."
TEAM="${RIPDIO_TEAM:-2MTQWDYRDQ}"
security find-identity -v -p codesigning | grep -q "Apple Development" || {
  echo "No Apple Development certificate. In Xcode: Settings > Apple Accounts > your team > Manage Certificates > + > Apple Development." >&2; exit 1; }

xcodegen generate >/dev/null
xcodebuild -project RIPdio.xcodeproj -scheme RIPdio -configuration Debug -derivedDataPath build/dd \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$TEAM" \
  ENABLE_DEBUG_DYLIB=NO build 2>&1 | grep -E "error:|BUILD SUCCEEDED"
APP=build/dd/Build/Products/Debug/RIPdio.app
codesign --verify --deep --strict "$APP"

osascript -e 'quit app "RIPdio"' 2>/dev/null || true
sleep 1
# Copying over an old install leaves stale files that break its signature: move the old copy
# to the Trash first (recoverable), then copy the new one in.
if [[ -d ~/Applications/RIPdio.app ]]; then
  osascript -e "tell application \"Finder\" to delete POSIX file \"$HOME/Applications/RIPdio.app\"" >/dev/null
fi
ditto "$APP" ~/Applications/RIPdio.app
codesign -dv ~/Applications/RIPdio.app 2>&1 | grep TeamIdentifier
open -g ~/Applications/RIPdio.app
