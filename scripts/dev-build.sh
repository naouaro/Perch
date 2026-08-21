#!/bin/bash
#
# Build and launch Perch from a fresh clone, without opening Xcode.
#
#   git clone https://github.com/<you>/Perch.git
#   cd Perch
#   ./scripts/dev-build.sh
#
# That's the whole developer quickstart. The build is ad-hoc signed, which is
# fine for the machine it was built on (notarization only matters for apps you
# give to OTHER people — for that, see scripts/release.sh).
#
set -euo pipefail
cd "$(dirname "$0")/.."

# ---- preflight, with actionable messages instead of xcodebuild's stack traces
if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "✗ Xcode isn't installed. Install it from the App Store, then run:"
  echo "    sudo xcode-select -s /Applications/Xcode.app"
  exit 1
fi
if ! xcodebuild -version >/dev/null 2>&1; then
  cat <<'MSG'
✗ Xcode is installed but the command line tools point at the wrong place.
  Fix it with:
    sudo xcode-select -s /Applications/Xcode.app
    sudo xcodebuild -license accept
MSG
  exit 1
fi

BUILD_DIR="${PERCH_BUILD_DIR:-$HOME/Library/Caches/perch-dev-build}"
APP="$BUILD_DIR/Build/Products/Debug/Perch.app"

echo "▸ Building Perch (first build takes a few minutes; warnings and errors will show)…"
LOG="$BUILD_DIR/build.log"
mkdir -p "$BUILD_DIR"

# Sign for real when this Mac holds a certificate for the project's team —
# that's what lights up iCloud sync. Everyone else (cloned the repo, different
# team) builds ad-hoc and entitlement-free, which runs fine locally; sync
# needs your own team + bundle ID (see README → Sync between your devices).
TEAM=$(sed -n 's/.*DEVELOPMENT_TEAM = \([A-Z0-9]\{10\}\);.*/\1/p' Perch.xcodeproj/project.pbxproj | head -1)
if [ -n "$TEAM" ] && security find-identity -v -p codesigning 2>/dev/null | grep -q "$TEAM"; then
  SIGNING=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration)
else
  SIGNING=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM=)
fi

xcodebuild -quiet -project Perch.xcodeproj -scheme Perch -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$BUILD_DIR" \
    "${SIGNING[@]}" \
    build 2>&1 | tee "$LOG" || true

if [ ! -d "$APP" ]; then
  echo "✗ Build failed. Last lines of the log ($LOG):"
  tail -20 "$LOG"
  exit 1
fi

echo "▸ Launching…"
# Replace a previous dev instance rather than piling up copies. Escape the
# path so pkill's regex matching can't be confused by special characters.
APP_RE=$(printf '%s' "$APP" | sed 's/[.[\*^$+?{}()|]/\\&/g')
pkill -f "$APP_RE" 2>/dev/null || true
open "$APP"

cat <<'MSG'

✓ Perch is running. First-run setup opens automatically and walks you through
  connecting Claude and Slack (~5 minutes, no code).

  Rebuild after changing code:  ./scripts/dev-build.sh
  Reset all local data:         delete the app's container via
                                ~/Library/Application Support/default.store*
MSG
