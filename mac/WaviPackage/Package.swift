// swift-tools-version: 6.2
// The native Mac app's code below the interface (PRD §6.21). The dependency direction is these target dependencies and
// nothing else: WaviKit (pure logic) ← WaviCore (system work) ← the WaviMac app (mac/project.yml); WaviCore also depends
// on the iPhone app's local Ristretto255 package (the PAKE group, one copy of libsodium's sources for both apps);
// WaviDaemon (the PTY daemon) depends on WaviKit and WaviCore (it hosts the dispatch engine while no app is attached) and
// WaviCli (the `wavi` command agents run) depends on WaviKit only. Do not add other edges.
//
// Tests run through Xcode's build system (`xcodebuild test -scheme WaviPackage-Package`, `npm run check:mac`): plain
// `swift test` copies WaviKit's String Catalog without compiling it, so the English vectors would see the Chinese keys.
import PackageDescription

/// libghostty-vt, the daemon's headless terminal (PRD §6.21): the official prebuilt static library, downloaded into
/// mac/Vendor by mac/fetch-vendor.sh (run by mac/check.sh).
let ghosttyVt = Context.packageDirectory + "/../Vendor/GhosttyVt"
/// Its headers include each other as <ghostty/vt/…>: every target that imports CGhosttyVt, directly or through
/// WaviDaemon, needs the folder on its search path.
let ghosttyVtHeaders: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I" + ghosttyVt + "/include"])]

let package = Package(
  name: "WaviPackage",
  // The language the strings are written in: the keys of Localizable.xcstrings are the Chinese text.
  defaultLocalization: "zh-Hans",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "WaviKit", targets: ["WaviKit"]),
    .library(name: "WaviCore", targets: ["WaviCore"]),
    .executable(name: "WaviDaemon", targets: ["WaviDaemon"]),
    .executable(name: "WaviCli", targets: ["WaviCli"]),
  ],
  dependencies: [.package(path: "../../ios/Packages/Ristretto255")],
  targets: [
    .target(name: "WaviKit", resources: [.process("Resources")]),
    // Resources/lowlight.js: the code highlighter's grammars (CodeHighlighter.swift), run in JavaScriptCore.
    .target(
      name: "WaviCore", dependencies: ["WaviKit", .product(name: "CRistretto255", package: "Ristretto255")],
      resources: [.copy("Resources/lowlight.js")]),
    .systemLibrary(name: "CGhosttyVt", path: "Sources/CGhosttyVt"),
    .executableTarget(
      name: "WaviDaemon",
      dependencies: ["WaviKit", "WaviCore", "CGhosttyVt"],
      swiftSettings: ghosttyVtHeaders,
      linkerSettings: [.unsafeFlags(["-L" + ghosttyVt + "/lib"])]
    ),
    // `wavi`, embedded in the app next to the daemon (mac/project.yml), so dispatch needs no Node and no checkout.
    .executableTarget(name: "WaviCli", dependencies: ["WaviKit"]),
    .testTarget(name: "WaviKitTests", dependencies: ["WaviKit"], resources: [.copy("Vectors")]),
    .testTarget(name: "WaviCoreTests", dependencies: ["WaviCore"], resources: [.copy("Samples")]),
    .testTarget(name: "WaviDaemonTests", dependencies: ["WaviDaemon", "WaviCore"], swiftSettings: ghosttyVtHeaders),
  ],
  swiftLanguageModes: [.v6]
)
