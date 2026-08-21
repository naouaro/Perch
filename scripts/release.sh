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

echo "▸ Archiving…"
# CODE_SIGN_ENTITLEMENTS is stripped: the public build ships without the
# iCloud entitlement, because Developer ID + CloudKit needs a Developer ID
# provisioning profile (not set up yet — dev/Xcode builds sync, the DMG
# doesn't). Remove the override once that profile exists.
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIG" \
  -destination 'generic/platform=macOS' \
  -archivePath "$BUILD_DIR/Perch.xcarchive" \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_ENTITLEMENTS= \
  OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime" \
  archive | grep -E "error:|ARCHIVE" || true

APP_PATH="$BUILD_DIR/Perch.xcarchive/Products/Applications/$APP_NAME"
[ -d "$APP_PATH" ] || { echo "✗ Archive produced no app at $APP_PATH"; exit 1; }

# Hardened runtime is required for notarization. Exactly one exemption is
# needed: dlopening Homebrew's libodbc.dylib (Perch/Services/ODBC.swift),
# which isn't signed by our team — used only by the optional SQL mirror.
# Spawning the claude/ant CLIs needs nothing (subprocesses run under their
# own code identity), and the network entitlements only apply under App
# Sandbox, which this build doesn't use.
echo "▸ Re-signing with hardened runtime…"
cat > "$BUILD_DIR/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <!-- dlopen of Homebrew's unsigned-by-us libodbc.dylib (SQL mirror). -->
    <key>com.apple.security.cs.disable-library-validation</key><true/>
</dict>
</plist>
PLIST

codesign --force --deep --timestamp --options=runtime \
  --entitlements "$BUILD_DIR/entitlements.plist" \
  --sign "$IDENTITY" "$APP_PATH"

codesign --verify --strict --verbose=2 "$APP_PATH"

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
