#!/bin/zsh
# Builds Resources/AppIcon/AppIcon.icns from Resources/AppIcon/sunpulse-icon-source.png.
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="Resources/AppIcon/sunpulse-icon-source.png"
OUT="Resources/AppIcon"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

swift scripts/make-icon.swift "$SRC" "$TMP/icon-1024.png"
cp "$TMP/icon-1024.png" "$OUT/icon-1024.png"
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon-1024.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$TMP/icon-1024.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$OUT/AppIcon.icns"
echo "Built $OUT/AppIcon.icns"
