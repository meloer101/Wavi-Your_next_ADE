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
  layer_imports WaviPackage/Sources/WaviDaemon 'AppKit|SwiftUI'
  layer_imports WaviPackage/Sources/WaviCli 'AppKit|SwiftUI|WaviCore|CRistretto255|CGhosttyVt'
)"
if [ -n "$violations" ]; then
  echo "$violations"
  echo "layer imports: WaviKit imports no AppKit / SwiftUI / UIKit / WaviCore / CRistretto255, WaviDaemon no AppKit / SwiftUI, WaviCli no AppKit / SwiftUI / UIKit / WaviCore / CRistretto255 / CGhosttyVt"
  exit 1
fi

echo "== button states"
# A plain or borderless button draws no hover (and plain no press): buttons use StateButtonStyle
# (WaviMac/Shell/ButtonStates.swift, Figma 161C). One that draws its own states says why after `// plain:`.
bare_buttons="$(grep -rnE '\.buttonStyle\((\.plain|\.borderless|PlainButtonStyle\(\)|BorderlessButtonStyle\(\))\)' --include='*.swift' WaviMac |
  grep -vE '// plain: [^[:space:]]' || true)"
if [ -n "$bare_buttons" ]; then
  echo "$bare_buttons"
  echo "button states: use .stateIcon / .stateText / .stateChip / .stateLine / .stateRow(radius:) (ButtonStates.swift), or end the line with \`// plain: <why it draws its own states>\`"
  exit 1
fi

echo "== temporary folders"
# `mkdtemp(&array)` hands back a pointer that is dead once the call returns: an optimised build read the folder's path
# back empty (a git index landed in worktrees as `index`). Read the path inside `withUnsafeMutableBufferPointer`.
dangling="$(grep -rnE 'mk[ds]temp\(&' --include='*.swift' WaviMac WaviPackage/Sources || true)"
if [ -n "$dangling" ]; then
  echo "$dangling"
  echo "temporary folders: call mkdtemp / mkstemp inside template.withUnsafeMutableBufferPointer and read the path there"
  exit 1
fi

echo "== window shadows"
# A borderless window with a clear background gets AppKit's shadow traced from its content's alpha; glass leaves none
# to trace, so the shadow and its hairline go around the window's square frame (the menu bar task panel, 2026-12-21).
# Glass panels leave `hasShadow` off and let the glass be the edge; one whose content is an opaque shape says so.
shadows="$(grep -rnE 'hasShadow[[:space:]]*=[[:space:]]*true' --include='*.swift' WaviMac WaviPackage/Sources \
  | grep -v '// shadow: ' || true)"
if [ -n "$shadows" ]; then
  echo "$shadows"
  echo "window shadows: a borderless glass window keeps hasShadow = false; an opaque one ends the line with \`// shadow: <what opaque shape the shadow traces>\`"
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

echo "== swift test (vendored SwiftTerm: Wavi's patches)"
log=DerivedData/swiftterm-test.log
if (cd Packages/SwiftTerm && swift test) >"$log" 2>&1; then
  grep -E 'Executed [0-9]+ tests' "$log" | tail -1
else
  grep -E 'error:|failed' "$log" || tail -30 "$log"
  echo "swift test (SwiftTerm) failed; full log: mac/$log"
  exit 1
fi

echo "== swift format lint"
swift format lint --strict --recursive WaviMac WaviPackage/Package.swift WaviPackage/Sources WaviPackage/Tests

echo "== xcodegen + xcodebuild build (WaviMac)"
xcodegen --quiet
# Unsigned here (CI has no certificate); the linker still signs ad hoc, so the built app opens on this Mac.
xcodebuild build -quiet -project WaviMac.xcodeproj -scheme WaviMac -destination "$destination" \
  -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO
echo "== periphery (unused code in WaviKit, WaviCore, WaviDaemon)"
# Two scans, because the ported logic the app does not call yet is read by the package's tests until N3 wires it: the
# app with the daemon (Xcode project), and the package with its tests (SwiftPM). A declaration unused in both is dead.
# Codable and Hashable properties are the wire's and the keys': read by synthesized code periphery does not see.
# mac/periphery-baseline.json holds the USRs already known (mostly app-facing API N3 has not wired yet);
# WAVI_WRITE_PERIPHERY_BASELINE=1 rewrites it from this run. The app's own findings are printed, not failed (N3).
if command -v periphery >/dev/null; then
  flags=(--format json --relative-results --disable-update-check --quiet --retain-codable-properties
    --retain-hashable-properties)
  periphery scan --project WaviMac.xcodeproj --schemes WaviMac WaviDaemon "${flags[@]}" -- -destination "$destination" \
    >DerivedData/periphery-app.json 2>DerivedData/periphery.log || {
    tail -20 DerivedData/periphery.log
    exit 1
  }
  (cd WaviPackage && periphery scan "${flags[@]}") >DerivedData/periphery-package.json 2>>DerivedData/periphery.log || {
    tail -20 DerivedData/periphery.log
    exit 1
  }
  node -e '
    const fs = require("fs")
    const [app, pkg] = ["DerivedData/periphery-app.json", "DerivedData/periphery-package.json"].map((f) =>
      JSON.parse(fs.readFileSync(f, "utf8")))
    const dead = (r) => r.hints.some((h) => h === "unused" || h === "assignOnlyProperty")
    const line = (r) => `${r.hints.join(",")} ${r.kind} ${r.name} ${r.location}`
    const inApp = new Set(app.filter(dead).map((r) => r.location.replace(/^WaviPackage\//, "")))
    const both = pkg.filter((r) => dead(r) && r.location.startsWith("Sources/") && inApp.has(r.location))
    const baselinePath = "periphery-baseline.json"
    if (process.env.WAVI_WRITE_PERIPHERY_BASELINE === "1") {
      const usrs = [...new Set(both.flatMap((r) => r.ids))].sort()
      fs.writeFileSync(baselinePath, JSON.stringify({ v1: { usrs } }, null, 2) + "\n")
      console.log(`wrote ${usrs.length} USRs to mac/${baselinePath}`)
    }
    const known = new Set(JSON.parse(fs.readFileSync(baselinePath, "utf8")).v1.usrs)
    const fresh = both.filter((r) => !r.ids.some((id) => known.has(id)))
    const appOnly = app.filter((r) => dead(r) && r.location.startsWith("WaviMac/"))
    if (appOnly.length) console.log(`app (N3, not failed):\n  ${appOnly.map(line).join("\n  ")}`)
    if (fresh.length) {
      console.log(`unused in the app and the tests:\n  ${fresh.map(line).join("\n  ")}`)
      process.exit(1)
    }
  '
else
  echo "periphery is not installed (brew install periphery): skipped"
fi

echo "check:mac passed: mac/DerivedData/Build/Products/Debug/WaviMac.app"
