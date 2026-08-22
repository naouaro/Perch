#!/bin/bash
#
# Builds a signed, notarized Perch.app and packages it as a DMG that a
# non-technical person can double-click.
#
# This is the difference between "clone the repo and install Xcode" and
# "download, drag to Applications, open". Without notarization macOS refuses
# to launch the app at all ("Apple could not verify Perch is free of malware"),
# and most people stop there.
#
# One-time setup
# --------------
#   1. Join the Apple Developer Program ($99/yr) if you haven't.
#   2. In Xcode → Settings → Accounts, download a "Developer ID Application"
#      certificate. (Developer ID = distributed outside the App Store.)
#   3. Create an app-specific password at appleid.apple.com → Sign-In and
#      Security → App-Specific Passwords.
#   4. Store the notarization credentials once:
#
#        xcrun notarytool store-credentials perch-notary \
#          --apple-id "you@example.com" \
#          --team-id "YOURTEAMID" \
#          --password "abcd-efgh-ijkl-mnop"
#
# Then just: ./scripts/release.sh
#
set -euo pipefail

SCHEME="Perch"
PROJECT="Perch.xcodeproj"
CONFIG="Release"
KEYCHAIN_PROFILE="${NOTARY_PROFILE:-perch-notary}"
BUILD_DIR="$(pwd)/.release"
APP_NAME="Perch.app"

cd "$(dirname "$0")/.."

echo "▸ Checking for a Developer ID certificate…"
if ! security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
  cat <<'MSG'
✗ No "Developer ID Application" certificate found.

  Without one, the build can't be notarized and macOS will refuse to open it
  on anyone else's machine. Add it in Xcode → Settings → Accounts → Manage
  Certificates → + → Developer ID Application.

  (An "Apple Development" certificate is not enough — that only works on
  machines registered to your account.)
MSG
  exit 1
fi

IDENTITY=$(security find-identity -v -p codesigning \
  | grep "Developer ID Application" | head -1 \
  | sed -E 's/.*"(.*)"/\1/')
echo "  using: $IDENTITY"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# The team that owns the Developer ID cert and the iCloud container.
TEAM_ID=$(security find-identity -v -p codesigning \
  | grep "Developer ID Application" | head -1 \
  | sed -E 's/.*\(([A-Z0-9]{10})\).*/\1/')

echo "▸ Archiving (automatic signing so the CloudKit container is provisioned)…"
# Automatic signing + hardened runtime, keeping the project's entitlements
# (Perch/Perch-macOS.entitlements: iCloud + the ODBC library-validation
# exemption). This is what lets a *distributed* DMG sync over iCloud, not just
# local Xcode builds — a Developer ID build carrying the iCloud entitlement
# needs a matching provisioning profile, which the export step below mints.
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIG" \
  -destination 'generic/platform=macOS' \
  -archivePath "$BUILD_DIR/Perch.xcarchive" \
  -allowProvisioningUpdates \
  CODE_SIGN_STYLE=Automatic \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  ENABLE_HARDENED_RUNTIME=YES \
  archive | grep -E "error:|ARCHIVE" || true

[ -d "$BUILD_DIR/Perch.xcarchive" ] || { echo "✗ Archive failed"; exit 1; }

echo "▸ Exporting a Developer ID build (embeds the CloudKit provisioning profile)…"
cat > "$BUILD_DIR/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>developer-id</string>
    <key>teamID</key><string>$TEAM_ID</string>
    <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
PLIST

if ! xcodebuild -exportArchive \
  -archivePath "$BUILD_DIR/Perch.xcarchive" \
  -exportPath "$BUILD_DIR/export" \
  -exportOptionsPlist "$BUILD_DIR/export.plist" \
  -allowProvisioningUpdates 2>&1 | tee "$BUILD_DIR/export.log" | grep -E "error:|EXPORT SUCCEEDED" ; then
  true
fi

APP_PATH="$BUILD_DIR/export/$APP_NAME"
if [ ! -d "$APP_PATH" ]; then
  cat <<MSG
✗ Export failed — no app at $APP_PATH. See $BUILD_DIR/export.log.

  If it complains it can't create a Developer ID provisioning profile for the
  iCloud capability, create it once in the Apple Developer portal:
    developer.apple.com/account → Certificates, IDs & Profiles →
    Identifiers → ai.squadcode.perch → enable iCloud (CloudKit) →
    Profiles → + → "Developer ID" → select that App ID → download,
  then re-run this script.
MSG
  exit 1
fi

echo "▸ Verifying signature and entitlements…"
codesign --verify --strict --verbose=2 "$APP_PATH"
codesign -d --entitlements - "$APP_PATH" 2>/dev/null | grep -q "icloud" \
  && echo "  ✓ iCloud entitlement present — distributed build will sync" \
  || echo "  ⚠︎ iCloud entitlement missing — sync won't work in this build"

echo "▸ Packaging…"
DMG_DIR="$BUILD_DIR/dmg"
mkdir -p "$DMG_DIR"
cp -R "$APP_PATH" "$DMG_DIR/"
ln -s /Applications "$DMG_DIR/Applications"
DMG_PATH="$BUILD_DIR/Perch.dmg"
hdiutil create -volname "Perch" -srcfolder "$DMG_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null

echo "▸ Notarizing (this takes a few minutes)…"
if ! xcrun notarytool submit "$DMG_PATH" --keychain-profile "$KEYCHAIN_PROFILE" --wait; then
  cat <<MSG
✗ Notarization failed. To see why:
    xcrun notarytool log <submission-id> --keychain-profile $KEYCHAIN_PROFILE
MSG
  exit 1
fi

echo "▸ Stapling…"
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"

echo
echo "✓ $DMG_PATH"
echo "  Signed, notarized, and stapled — it opens on any Mac with a double-click."
echo "  Attach it to a GitHub release: gh release create v0.1.0 '$DMG_PATH'"
