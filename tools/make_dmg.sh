#!/bin/bash
# Builds a Release, signs it with your Developer ID (secure timestamp), puts it
# in a DMG with a link to /Applications, has Apple notarize it and staples the
# ticket: dist/ForgePTZ-RM-IP-<version>.dmg
#
# Needs in local.env (not committed):
#   TEAM_ID=ABCDE12345
#   NOTARY_PROFILE=my-notary-profile
# The profile is made once in Terminal, with an app-specific password from appleid.apple.com:
#   xcrun notarytool store-credentials my-notary-profile --apple-id <Apple ID> --team-id ABCDE12345
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f local.env ] && source ./local.env
: "${TEAM_ID:?Set TEAM_ID in local.env}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE in local.env}"
if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  echo "No notarization credentials under profile '$NOTARY_PROFILE' (see the top of this script)." >&2
  exit 1
fi
NAME="ForgePTZ RM-IP"
find . -name '._*' -type f -delete 2>/dev/null || true  # also inside .git: they confuse git's pack index
xcodegen generate --quiet
WORK="$HOME/Library/Developer/ForgePTZRMIP-dmg"
rm -rf "$WORK"; mkdir -p "$WORK"
xcodebuild -project ForgePTZRMIP.xcodeproj -scheme ForgePTZRMIP -configuration Release \
  -derivedDataPath "$WORK/derived" -quiet build \
  CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$TEAM_ID" \
  OTHER_CODE_SIGN_FLAGS="--timestamp" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
APP="$WORK/derived/Build/Products/Release/$NAME.app"
VERSION=$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)
codesign --verify --deep --strict "$APP"
STAGE="$WORK/stage"; mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$NAME.app"
ln -s /Applications "$STAGE/Applications"
DMG="$WORK/ForgePTZ-RM-IP-$VERSION.dmg"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -format UDZO -ov "$DMG" >/dev/null
codesign --sign "Developer ID Application" --timestamp "$DMG"
echo "Sending to Apple for notarization (takes a few minutes)…"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"
mkdir -p dist
cp "$DMG" dist/
find dist -name '._*' -delete 2>/dev/null || true
echo "Ready: dist/$(basename "$DMG")"
