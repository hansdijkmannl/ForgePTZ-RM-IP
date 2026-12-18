#!/bin/bash
# Renders tools/make_icon.swift (variant a, b or c; default a) into
# Sources/Resources/AppIcon.icns. The iconset is assembled in a temp dir:
# iconutil chokes on ._* files on exFAT.
set -euo pipefail
cd "$(dirname "$0")/.."
VARIANT="${1:-a}"
TMP=$(mktemp -d)
cp tools/make_icon.swift "$TMP/main.swift"
swiftc -O "$TMP/main.swift" -o "$TMP/make_icon"
"$TMP/make_icon" "$TMP/icon.png" "$VARIANT"
SET="$TMP/AppIcon.iconset"
mkdir "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$TMP/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
mkdir -p Sources/Resources
iconutil -c icns "$SET" -o Sources/Resources/AppIcon.icns
rm -rf "$TMP"
echo "Sources/Resources/AppIcon.icns (variant $VARIANT)"
