#!/bin/bash
# Builds WaviDaemon (PRD §6.21) in Release as one universal binary (arm64 + x86_64) into out/daemon/WaviDaemon, where the
# Electron app starts it from in a checkout (`npm run dev`, the linked install) and electron-builder copies it to
# Contents/Resources/daemon (electron-builder.yml `extraResources`), signed with the rest of the bundle. Universal, so
# the one file serves both the arm64 and the x64 download without a per-arch packaging rule. libghostty-vt is linked
# statically (mac/fetch-vendor.sh); the binary needs nothing beside it but the system's Swift runtime (macOS 26).
# Run by `npm run build`.
set -euo pipefail
cd "$(dirname "$0")"
./fetch-vendor.sh
build=(swift build --package-path WaviPackage -c release --arch arm64 --arch x86_64)
"${build[@]}" --product WaviDaemon
mkdir -p ../out/daemon
# A new file, not an overwrite: a daemon running from the old one keeps its pages.
cp "$("${build[@]}" --show-bin-path)/WaviDaemon" ../out/daemon/WaviDaemon.tmp
mv -f ../out/daemon/WaviDaemon.tmp ../out/daemon/WaviDaemon
