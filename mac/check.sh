#!/bin/bash
# `npm run check:mac`: the native app's checks (PRD §6.21), run by `npm run check` after the TS ones.
# The package's tests are built by xcodebuild, not `swift build`: SwiftPM's own build copies WaviKit's String Catalog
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
  layer_imports WaviPackage/Sources/WaviKit 'AppKit|SwiftUI|UIKit|WaviCore|CRistretto255'
  layer_imports WaviPackage/Sources/WaviDaemon 'AppKit|SwiftUI|WaviCore|CRistretto255'
)"
if [ -n "$violations" ]; then
  echo "$violations"
  echo "layer imports: WaviKit imports no AppKit / SwiftUI / UIKit / WaviCore / CRistretto255, WaviDaemon no AppKit / SwiftUI / WaviCore / CRistretto255"
  exit 1
fi

echo "== libghostty-vt (WaviDaemon)"
./fetch-vendor.sh

echo "== launch keys only in Debug"
# The -Wavi… launch arguments (preview screens, snapshots) are for Debug builds: a Release app reads none of them.
# Flags every `forKey: "Wavi…"` in the app that is not inside an `#if DEBUG` block (nesting and #else followed).
launch_keys="$(
  find WaviMac -name '*.swift' -print0 | xargs -0 awk '
    FNR == 1 { depth = 0 }
    /^[[:space:]]*#if[[:space:]]/ { depth++; debug[depth] = ($0 ~ /^[[:space:]]*#if[[:space:]]+DEBUG[[:space:]]*$/); next }
    /^[[:space:]]*#elseif[[:space:]]/ { debug[depth] = 0; next }
    /^[[:space:]]*#else/ { debug[depth] = !debug[depth]; next }
    /^[[:space:]]*#endif/ { depth--; next }
    /forKey:[[:space:]]*"Wavi/ {
      inside = 0
      for (i = 1; i <= depth; i++) if (debug[i]) inside = 1
      if (!inside) print FILENAME ":" FNR ": " $0
    }'
)"
if [ -n "$launch_keys" ]; then
  echo "$launch_keys"
  echo "launch keys: read -Wavi… launch arguments only inside #if DEBUG"
  exit 1
fi

echo "== xcodebuild build-for-testing + xctest (WaviPackage)"
# Built by xcodebuild, run by `xcrun xctest`: `xcodebuild test` first claims this Mac as a test device through the
# instruments server, and that step can hang for good at 0 % CPU (2026-12-09, `-[DVTLocalComputer
# primaryInstrumentsServer]` blocked in mach_msg_send). xctest runs the Swift Testing and XCTest cases without it.
# The full logs go to files; the terminal gets the test results (and the log's path on failure).
log=DerivedData/test.log
mkdir -p DerivedData
if ! (cd WaviPackage && xcodebuild build-for-testing -scheme WaviPackage-Package -destination "$destination" \
  -derivedDataPath ../DerivedData) >"$log" 2>&1; then
  grep -E 'error:' "$log" || tail -30 "$log"
  echo "xcodebuild build-for-testing failed; full log: mac/$log"
  exit 1
fi
for bundle in DerivedData/Build/Products/Debug/*Tests.xctest; do
  bundle_log="DerivedData/$(basename "$bundle" .xctest).log"
  # The test bundles are built with coverage on; its profile would land in the working folder.
  if LLVM_PROFILE_FILE=/dev/null xcrun xctest "$bundle" >"$bundle_log" 2>&1; then
    # Only a summary: when the output changes and nothing matches, the last lines stand in.
    grep -E '^\S*(✔ Test [a-zA-Z]+\(|✔ Test run)' "$bundle_log" || tail -5 "$bundle_log"
  else
    grep -E 'error:|✘' "$bundle_log" || tail -30 "$bundle_log"
    echo "xctest $(basename "$bundle") failed; full log: mac/$bundle_log"
    exit 1
  fi
done

echo "== swift format lint"
swift format lint --strict --recursive WaviMac WaviPackage/Package.swift WaviPackage/Sources WaviPackage/Tests

echo "== xcodegen + xcodebuild build (WaviMac)"
xcodegen --quiet
# Unsigned here (CI has no certificate); the linker still signs ad hoc, so the built app opens on this Mac.
xcodebuild build -quiet -project WaviMac.xcodeproj -scheme WaviMac -destination "$destination" \
  -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO
echo "check:mac passed: mac/DerivedData/Build/Products/Debug/WaviMac.app"
