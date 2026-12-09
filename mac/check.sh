#!/bin/bash
# `npm run check:mac`: the native app's checks (PRD §6.21), run by `npm run check` after the TS ones.
# The package's tests run through xcodebuild, not `swift test`: SwiftPM's own build copies WaviKit's String Catalog
# without compiling it (Package.swift). Dead-code checking (periphery) is not set up yet.
set -euo pipefail
cd "$(dirname "$0")"

# The release workflow runs `npm run check` on a macOS 15 runner, which cannot run macOS 26 code; ci.yml checks the
# native app on macos-26 (.github/workflows/*.yml).
if [ "${WAVI_SKIP_CHECK_MAC:-}" = 1 ]; then
  echo "check:mac skipped (WAVI_SKIP_CHECK_MAC=1)"
  exit 0
fi

destination="platform=macOS,arch=$(uname -m)"

echo "== layer imports"
# What the target dependencies cannot stop: system UI frameworks in the pure layers, and WaviCore reached through an
# import the package graph would refuse anyway (kept for a clear message).
layer_imports() { # <folder> <module|module…>
  grep -rnE "^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+((typealias|struct|class|enum|protocol|let|var|func)[[:space:]]+)?($2)([.[:space:]]|$)" \
    --include='*.swift' "$1" || true
}
violations="$(
  layer_imports WaviPackage/Sources/WaviKit 'AppKit|SwiftUI|UIKit|WaviCore'
  layer_imports WaviPackage/Sources/WaviDaemon 'AppKit|SwiftUI|WaviCore'
)"
if [ -n "$violations" ]; then
  echo "$violations"
  echo "layer imports: WaviKit imports no AppKit / SwiftUI / UIKit / WaviCore, WaviDaemon no AppKit / SwiftUI / WaviCore"
  exit 1
fi

echo "== libghostty-vt (WaviDaemon)"
./fetch-vendor.sh

echo "== xcodebuild test (WaviPackage)"
# The full log goes to a file; the terminal gets the test results (and the log's path on failure).
log=DerivedData/test.log
mkdir -p DerivedData
if (cd WaviPackage && xcodebuild test -scheme WaviPackage-Package -destination "$destination" \
  -derivedDataPath ../DerivedData) >"$log" 2>&1; then
  # Only a summary: when Xcode's output changes and nothing matches, the last lines stand in.
  grep -E '^\S*(✔ Test [a-zA-Z]+\(|✔ Test run)' "$log" || tail -5 "$log"
else
  grep -E 'error:|✘' "$log" || tail -30 "$log"
  echo "xcodebuild test failed; full log: mac/$log"
  exit 1
fi

echo "== swift format lint"
swift format lint --strict --recursive WaviMac WaviPackage/Package.swift WaviPackage/Sources WaviPackage/Tests

echo "== xcodegen + xcodebuild build (WaviMac)"
xcodegen --quiet
# Unsigned here (CI has no certificate); the linker still signs ad hoc, so the built app opens on this Mac.
xcodebuild build -quiet -project WaviMac.xcodeproj -scheme WaviMac -destination "$destination" \
  -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO
echo "check:mac passed: mac/DerivedData/Build/Products/Debug/WaviMac.app"
