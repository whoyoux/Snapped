#!/bin/zsh
# Generates Resources/AppIcon.icns from an SVG (default: design/viewfinder-6-grid.svg)
# Usage: scripts/make-icon.sh [path/to/logo.svg]
set -euo pipefail
cd "$(dirname "$0")/.."
SVG="${1:-design/viewfinder-6-grid.svg}"
TMP=$(mktemp -d)
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET"
swiftc -O scripts/svg2png.swift -o "$TMP/svg2png" 2>/dev/null
for s in 16 32 128 256 512; do
    "$TMP/svg2png" "$SVG" "$SET/icon_${s}x${s}.png" $s
    "$TMP/svg2png" "$SVG" "$SET/icon_${s}x${s}@2x.png" $((s * 2))
done
mkdir -p Resources
iconutil -c icns "$SET" -o Resources/AppIcon.icns
cp "$SVG" Resources/AppIcon.svg
rm -rf "$TMP"
echo "Resources/AppIcon.icns <- $SVG"
