#!/bin/sh
# Renders the DJ app's icon (scripts/app-icon.svg) at every size its icon set needs.
# Needs rsvg-convert (brew install librsvg).
set -e
cd "$(dirname "$0")/.."
out=App/Assets.xcassets/AppIcon.appiconset
for s in 16 32 128 256 512; do
    rsvg-convert -w $s -h $s scripts/app-icon.svg -o "$out/icon_${s}x${s}@1x.png"
    rsvg-convert -w $((s * 2)) -h $((s * 2)) scripts/app-icon.svg -o "$out/icon_${s}x${s}@2x.png"
done
