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

echo "== swift build"
swift build --package-path WaviPackage

echo "== xcodebuild test (WaviPackage)"
# The full log goes to a file; the terminal gets the test results (and the log's path on failure).
log=DerivedData/test.log
mkdir -p DerivedData
if (cd WaviPackage && xcodebuild test -scheme WaviPackage-Package -destination "$destination" \
  -derivedDataPath ../DerivedData) >"$log" 2>&1; then
  grep -E '^\S*(✔ Test [a-zA-Z]+\(|✔ Test run)' "$log"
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
