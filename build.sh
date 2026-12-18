#!/bin/bash
# Builds the app and installs it in ~/Applications.
#   ./build.sh            Release build
#   CONFIG=Debug ./build.sh
# Signing: ad-hoc by default. To sign with your Developer ID (so macOS keeps the
# Local Network permission across rebuilds), put this in local.env (not committed):
#   TEAM_ID=ABCDE12345
set -euo pipefail
cd "$(dirname "$0")"
[ -f local.env ] && source ./local.env
# exFAT and network volumes get ._* AppleDouble files that break the build.
find . -name '._*' -type f -delete 2>/dev/null || true  # also inside .git: they confuse git's pack index
xcodegen generate --quiet
NAME="ForgePTZ RM-IP"
CONFIG="${CONFIG:-Release}"
# Build products stay on the internal disk: ._* sidecars inside an .app bundle
# on exFAT would break its signature.
DERIVED="$HOME/Library/Developer/ForgePTZRMIP-build"
SIGN=()
if [ -n "${TEAM_ID:-}" ]; then
  SIGN=(CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$TEAM_ID")
fi
xcodebuild -project ForgePTZRMIP.xcodeproj -scheme ForgePTZRMIP -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED" -quiet build ${SIGN[@]+"${SIGN[@]}"}
APP="$DERIVED/Build/Products/$CONFIG/$NAME.app"
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/$NAME.app"
ditto "$APP" "$HOME/Applications/$NAME.app"
echo "Installed: $HOME/Applications/$NAME.app ($(du -sh "$APP" | cut -f1))"
