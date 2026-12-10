#!/bin/sh
# Builds Marquee DJ for distribution outside the App Store: archives it (universal, Developer ID,
# hardened runtime), wraps it in Marquee-DJ-<version>.dmg, and notarises it when the keychain
# profile `marquee-notary` works (see apple/scripts/make-mac-dmg.sh). Without it the DMG is still
# built and signed, and this says so.
#
#   DJ/scripts/make-dj-dmg.sh <version>
#
# It's written to DJ/build/release, or $MARQUEE_DMG_DIR.
set -eu

VERSION="${1:-}"
if [ -z "$VERSION" ]; then
  echo "usage: $0 <version>" >&2
  exit 2
fi

IDENTITY="Developer ID Application: Stephen Packer (64L6B86X7S)"
TEAM="64L6B86X7S"
PROFILE="marquee-notary"
DJ_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${MARQUEE_DMG_DIR:-$DJ_DIR/build/release}"
DMG="$OUT/Marquee-DJ-$VERSION.dmg"
ARCHIVE="$OUT/MarqueeDJ.xcarchive"
STAGE="$OUT/dmg"

cd "$DJ_DIR"
if [ ! -d Models/HTDemucs.mlpackage ]; then
  echo "error: no stems model. Make it first: python DJ/scripts/make-stems-model.py (see the script for its packages)." >&2
  exit 1
fi
xcodegen generate >/dev/null

BUILT_VERSION="$(xcodebuild -project MarqueeDJ.xcodeproj -scheme MarqueeDJ -showBuildSettings 2>/dev/null | awk -F' = ' '/ MARKETING_VERSION = /{print $2; exit}')"
if [ "$BUILT_VERSION" != "$VERSION" ]; then
  echo "note: project.yml's MARKETING_VERSION is $BUILT_VERSION; the DMG is named $VERSION." >&2
fi

mkdir -p "$OUT"
rm -rf "$ARCHIVE" "$STAGE" "$DMG"

echo "== Archiving (arm64 and x86_64)"
xcodebuild archive \
  -project MarqueeDJ.xcodeproj \
  -scheme MarqueeDJ \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$ARCHIVE" \
  -derivedDataPath "$OUT/DerivedData" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  DEVELOPMENT_TEAM="$TEAM" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  PROVISIONING_PROFILE_SPECIFIER= \
  ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS="--timestamp" \
  -quiet

APP="$ARCHIVE/Products/Applications/Marquee DJ.app"
[ -d "$APP" ] || { echo "error: no app in the archive" >&2; exit 1; }

echo "== Checking the signature"
codesign --verify --deep --strict --verbose=1 "$APP"
codesign -dv "$APP" 2>&1 | grep -E 'Authority=Developer ID Application|flags=|Timestamp=' || true
lipo -info "$APP/Contents/MacOS/Marquee DJ"

echo "== Making the disk image"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Marquee DJ.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Marquee DJ" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
codesign --verify --verbose=1 "$DMG"

if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "== Notarising (this waits for Apple)"
  LOG="$OUT/notarytool.log"
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait | tee "$LOG"
  grep -q 'status: Accepted' "$LOG" || { echo "error: Apple didn't accept it" >&2; exit 1; }
  xcrun stapler staple "$DMG"
  echo "== Done, notarised and stapled: $DMG"
else
  echo "== NOTARISING WAS SKIPPED (the keychain profile '$PROFILE' doesn't work)."
  echo "   The DMG is built and signed; Gatekeeper asks before it opens the first time:"
  echo "   $DMG"
fi
