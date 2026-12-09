// swift-tools-version: 6.2
// The native Mac app's code below the interface (PRD §6.21). The dependency direction is these target dependencies and
// nothing else: WaviKit (pure logic) ← WaviCore (system work) ← the WaviMac app (mac/project.yml); WaviDaemon (the PTY
// daemon) depends on WaviKit only. Do not add other edges.
//
// Tests run through Xcode's build system (`xcodebuild test -scheme WaviPackage-Package`, `npm run check:mac`): plain
// `swift test` copies WaviKit's String Catalog without compiling it, so the English vectors would see the Chinese keys.
import PackageDescription

let package = Package(
  name: "WaviPackage",
  // The language the strings are written in: the keys of Localizable.xcstrings are the Chinese text.
  defaultLocalization: "zh-Hans",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "WaviKit", targets: ["WaviKit"]),
    .library(name: "WaviCore", targets: ["WaviCore"]),
    .executable(name: "WaviDaemon", targets: ["WaviDaemon"]),
  ],
  targets: [
    .target(name: "WaviKit", resources: [.process("Resources")]),
    .target(name: "WaviCore", dependencies: ["WaviKit"]),
    .executableTarget(name: "WaviDaemon", dependencies: ["WaviKit"]),
    .testTarget(name: "WaviKitTests", dependencies: ["WaviKit"], resources: [.copy("Vectors")]),
    .testTarget(name: "WaviCoreTests", dependencies: ["WaviCore"], resources: [.copy("Samples")]),
    .testTarget(name: "WaviDaemonTests", dependencies: ["WaviDaemon"]),
  ],
  swiftLanguageModes: [.v6]
)
