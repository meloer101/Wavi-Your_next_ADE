// swift-tools-version:5.9
// SwiftTerm 1.11.2 (https://github.com/migueldeicaza/SwiftTerm, tag v1.11.2, commit b1262db; MIT, LICENSE here and in
// THIRD_PARTY_NOTICES.md), the macOS sources only, kept in the repo so Wavi can patch it: 1.12 on needs the Metal
// toolchain or a build plugin (mac/project.yml). Wavi's changes, each marked `// Wavi:` where it is made:
// - `TerminalView.lineHeight`: the cell's height as a multiple of the font's line (设置 · 外观 · 行高, xterm's
//   `lineHeight`), with the glyphs centred in the taller cell.
// - `scrollWheel` is `open`: the app sends the wheel to a program with mouse reporting on or on the alternate screen
//   (mac/WaviMac/Terminal/TerminalSurface.swift `TerminalWheel`).
// - A CSI with a prefix or intermediates its handler does not read is ignored (`EscapeSequenceParser.dispatchCsi`):
//   kitty keyboard's `CSI ? u` restored the cursor. `Tests/SwiftTermTests` covers it (`swift test`, in mac/check.sh).
// - `Terminal.scroll` leaves a view scrolled up into the scrollback in place while output arrives (its `userScrolling`
//   flag was never set). `Tests/SwiftTermTests` covers it.
// - A view scrolled up into the scrollback shows no caret (`updateCursorPosition`, `showCursor`), as Ghostty draws it.
//   `Tests/SwiftTermTests` covers it.
// - Showing the cursor (`?25h`) places the caret on the cursor's cell first (`showCursor` through
//   `updateCursorPosition`): after a display update mid-redraw it showed on a cell of the drawing. `Tests/SwiftTermTests`
//   covers it.
import PackageDescription

let package = Package(
  name: "SwiftTerm",
  platforms: [.macOS(.v13)],
  products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
  targets: [
    .target(name: "SwiftTerm", path: "Sources/SwiftTerm"),
    .testTarget(name: "SwiftTermTests", dependencies: ["SwiftTerm"], path: "Tests/SwiftTermTests"),
  ],
  swiftLanguageVersions: [.v5]
)
