#!/bin/bash
# Downloads libghostty-vt (the official prebuilt XCFramework, MIT) into mac/Vendor/ (git-ignored): WaviDaemon's
# headless terminal (PRD §6.21). Nothing is installed globally and no Zig is needed. Idempotent: a present library is
# kept. `mac/check.sh` runs it first; run it yourself before building WaviPackage outside check.sh.
set -euo pipefail
cd "$(dirname "$0")"
VT_VERSION=1.0.2
VT_SHA256=15477209ce86ad1c944f217e925c84acf796ecc51aba7a935aaa1a7769890bd6
out=Vendor/GhosttyVt

if [ -f "$out/lib/libghostty-vt.a" ] && [ -f "$out/VERSION" ] && [ "$(cat "$out/VERSION")" = "$VT_VERSION" ]; then
  exit 0
fi
dl=$(mktemp -d)
trap 'rm -rf "$dl"' EXIT
curl -sSfL -o "$dl/vt.zip" "https://release.files.ghostty.org/libghostty-vt/$VT_VERSION/ghostty-vt-$VT_VERSION.xcframework.zip"
echo "$VT_SHA256  $dl/vt.zip" | shasum -a 256 -c - >/dev/null
unzip -qo "$dl/vt.zip" -d "$dl"
rm -rf "$out"
mkdir -p "$out/include" "$out/lib"
cp -R "$dl/ghostty-vt.xcframework/macos-arm64_x86_64/Headers/ghostty" "$out/include/"
# The universal (arm64 + x86_64) static library as shipped: the linker picks the slice it builds for.
cp "$dl/ghostty-vt.xcframework/macos-arm64_x86_64/libghostty-vt.a" "$out/lib/"
echo "$VT_VERSION" >"$out/VERSION"
echo "libghostty-vt $VT_VERSION in mac/$out"
