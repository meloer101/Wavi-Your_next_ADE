#!/usr/bin/env bash
# Regenerates every app-icon bitmap from the SVGs that src/renderer/app-shell/wavi-logo.test.ts writes
# (WAVI_WRITE_LOGO=1): build/icon.icns and a 1024 px build/icon.png from build/icon.svg (the macOS tile), the iPhone's
# AppIcon from build/icon-ios.svg (full bleed; iOS masks the corners), and the website's favicon and apple-touch-icon.
# Needs macOS (sips, iconutil) and the project's Electron (npm install).
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
master="$work/master.png"
iconset="$work/icon.iconset"

npx --no-install electron scripts/render-icon.cjs build/icon.svg "$master"
cp "$master" build/icon.png

mkdir "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$master" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" "$master" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o build/icon.icns
echo "wrote build/icon.icns ($(wc -c < build/icon.icns | tr -d ' ') bytes)"

ios="$work/ios.png"
npx --no-install electron scripts/render-icon.cjs build/icon-ios.svg "$ios"
cp "$ios" ios/Wavi/Assets.xcassets/AppIcon.appiconset/icon.png
sips -z 64 64 "$master" --out site/public/icon-64.png >/dev/null
sips -z 180 180 "$ios" --out site/public/icon-180.png >/dev/null
echo "wrote the iPhone AppIcon and site/public/icon-64.png, icon-180.png"
