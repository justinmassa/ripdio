#!/usr/bin/env bash
# Build, sign, notarize and package RIPdio for release.
#
#   scripts/release.sh --dry-run   check prerequisites and print the plan, build nothing
#   scripts/release.sh             do the real release
#
# Environment:
#   RIPDIO_TEAM_ID               required. Your Apple Developer Team ID.
#   RIPDIO_NOTARY_PROFILE        optional. Keychain profile for notarytool (default: ripdio-notary).
#   RIPDIO_SPARKLE_KEY_ACCOUNT   optional. Keychain account of the Sparkle key (default: Sparkle's own).
#
# Full walkthrough: docs/RELEASING.md
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
  esac
done

TEAM_ID="${RIPDIO_TEAM_ID:-}"
NOTARY_PROFILE="${RIPDIO_NOTARY_PROFILE:-ripdio-notary}"
KEY_ACCOUNT="${RIPDIO_SPARKLE_KEY_ACCOUNT:-}"

VERSION="$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\} *$/\1/p' project.yml | head -n1)"
BUILD_NUMBER="$(sed -n 's/^ *CURRENT_PROJECT_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\} *$/\1/p' project.yml | head -n1)"
# Each run gets its own folder, so nothing is ever deleted.
BUILD_DIR="$ROOT/build/release/${VERSION}-$(date +%Y%m%d-%H%M%S)"
ARCHIVE="$BUILD_DIR/RIPdio.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"
ZIP="$BUILD_DIR/RIPdio-$VERSION.zip"
APP="$EXPORT_DIR/RIPdio.app"

# ---------------------------------------------------------------- preflight
PROBLEMS=()
SIGN_UPDATE=""

add_problem() { PROBLEMS+=("$1"); }

if [[ -z "$VERSION" || -z "$BUILD_NUMBER" ]]; then
  add_problem "Could not read MARKETING_VERSION and CURRENT_PROJECT_VERSION from project.yml. Check that both are set under the RIPdio target settings."
fi

if [[ -z "$TEAM_ID" ]]; then
  add_problem "RIPDIO_TEAM_ID is not set. Find your Team ID at developer.apple.com/account (Membership details), then run: export RIPDIO_TEAM_ID=YOURTEAMID   (docs/RELEASING.md step 1)"
elif ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application:.*(${TEAM_ID})"; then
  add_problem "No \"Developer ID Application\" certificate for team ${TEAM_ID} in your keychain. In Xcode: Settings > Accounts > pick your team > Manage Certificates > + > Developer ID Application   (docs/RELEASING.md step 2)"
fi

if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  add_problem "Notary profile \"${NOTARY_PROFILE}\" is missing or not working. Create it once with: xcrun notarytool store-credentials \"${NOTARY_PROFILE}\" --apple-id YOUR_APPLE_ID --team-id \"\$RIPDIO_TEAM_ID\"   (it asks for an app-specific password; docs/RELEASING.md step 3)"
fi

for candidate in \
  "$ROOT/build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update" \
  "$ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update" \
  "$HOME"/Library/Developer/Xcode/DerivedData/RIPdio-*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update
do
  if [[ -x "$candidate" ]]; then SIGN_UPDATE="$candidate"; break; fi
done
if [[ -z "$SIGN_UPDATE" ]]; then
  add_problem "Sparkle's sign_update tool was not found. Resolve packages once with: xcodegen generate && xcodebuild -resolvePackageDependencies -project RIPdio.xcodeproj -scheme RIPdio -derivedDataPath build"
fi

if ! grep -Eq '^ *SUPublicEDKey: *"[^"]+"' project.yml; then
  add_problem "SUPublicEDKey in project.yml is still empty. Generate the Sparkle key and paste the public key between the quotes   (docs/RELEASING.md step 4)"
fi

if grep -q '<owner>' project.yml; then
  add_problem "SUFeedURL in project.yml still contains <owner>. Replace it with the GitHub account that hosts the repo   (docs/RELEASING.md step 5)"
fi

if (( ${#PROBLEMS[@]} > 0 )); then
  echo "RIPdio release: ${#PROBLEMS[@]} thing(s) to fix first." >&2
  echo >&2
  n=1
  for p in "${PROBLEMS[@]}"; do
    echo "  $n. $p" >&2
    n=$((n + 1))
  done
  echo >&2
  echo "Fix these, then run scripts/release.sh --dry-run again." >&2
  exit 1
fi

# Release download base, derived from SUFeedURL (preflight guarantees it has no placeholder).
FEED_URL="$(sed -n 's/^ *SUFeedURL: *"\{0,1\}\([^"]*\)"\{0,1\} *$/\1/p' project.yml | head -n1)"
RELEASE_BASE="${FEED_URL%/releases/latest/download/appcast.xml}"
if [[ -z "$FEED_URL" || "$RELEASE_BASE" == "$FEED_URL" ]]; then
  echo "SUFeedURL in project.yml must end in /releases/latest/download/appcast.xml (found: ${FEED_URL:-nothing})." >&2
  exit 1
fi
DOWNLOAD_URL="${RELEASE_BASE}/releases/download/v${VERSION}/RIPdio-${VERSION}.zip"

xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}

# ---------------------------------------------------------------- plan
SIGN_ARGS=()
if [[ -n "$KEY_ACCOUNT" ]]; then SIGN_ARGS=(--account "$KEY_ACCOUNT"); fi

cat <<PLAN
All prerequisites found.

Plan for RIPdio ${VERSION} (build ${BUILD_NUMBER}), team ${TEAM_ID}:
  1. xcodegen generate (team ID expanded from RIPDIO_TEAM_ID)
  2. xcodebuild archive      -> ${ARCHIVE}
  3. xcodebuild -exportArchive (Developer ID) -> ${APP}
  4. xcrun notarytool submit --wait (profile ${NOTARY_PROFILE})
  5. xcrun stapler staple
  6. ditto zip               -> ${ZIP}
  7. sign_update             (${SIGN_UPDATE})
  8. print the appcast <item>
PLAN

if (( DRY_RUN )); then
  echo
  echo "Dry run: nothing was built."
  exit 0
fi

# ---------------------------------------------------------------- build
export RIPDIO_TEAM_ID="$TEAM_ID"
mkdir -p "$BUILD_DIR"

echo "==> Generating the Xcode project"
xcodegen generate

echo "==> Archiving"
xcodebuild archive \
  -project RIPdio.xcodeproj -scheme RIPdio -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$ARCHIVE" \
  -derivedDataPath "$ROOT/build" \
  -quiet

echo "==> Exporting with Developer ID"
sed "s/__RIPDIO_TEAM_ID__/${TEAM_ID}/" scripts/ExportOptions.plist > "$EXPORT_OPTIONS"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -quiet

[[ -d "$APP" ]] || { echo "Export finished but $APP is missing." >&2; exit 1; }

echo "==> Notarizing (this can take a few minutes)"
NOTARY_ZIP="$BUILD_DIR/RIPdio-notarize.zip"
ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait

echo "==> Stapling"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

echo "==> Zipping"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "==> Signing the update with Sparkle"
SIGNATURE_LINE="$("$SIGN_UPDATE" ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} "$ZIP")"
ED_SIGNATURE="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$SIGNATURE_LINE")"
LENGTH="$(sed -n 's/.*length="\([^"]*\)".*/\1/p' <<<"$SIGNATURE_LINE")"
if [[ -z "$ED_SIGNATURE" || -z "$LENGTH" ]]; then
  echo "sign_update gave unexpected output: $SIGNATURE_LINE" >&2
  exit 1
fi

PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
cat <<ITEM

Done. Upload ${ZIP} to the GitHub release, and add this item to appcast.xml
(then upload appcast.xml too):

    <item>
      <title>Version ${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${BUILD_NUMBER}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="$(xml_escape "$DOWNLOAD_URL")"
                 sparkle:edSignature="$(xml_escape "$ED_SIGNATURE")"
                 length="$(xml_escape "$LENGTH")"
                 type="application/octet-stream"/>
    </item>

Check it: spctl -a -vv "${APP}"
  (expect: accepted, source=Notarized Developer ID)
ITEM
