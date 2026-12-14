// swift-tools-version:6.0
// The iOS 模拟器 view's capture and input (PRD F17, mac/project.yml): serve-sim 0.1.49's Swift sources
// (https://github.com/EvanBacon/serve-sim, packages/serve-sim; Apache-2.0, LICENSE here and in THIRD_PARTY_NOTICES.md),
// compiled into the app so it needs no Node.js. Upstream builds them as a Node addon (Sources/SimNative with node-swift);
// kept here are the files the addon's SimCapture and SimHID wrap, unmodified apart from a header naming their source:
// - Sources/SimNativeSupport: all of upstream's SimNativeSupport.
// - Sources/ServeSim: upstream's Sources/SimNative without sim-module.swift (the node-swift bindings) and
//   AccessibilityBridge.swift (the /ax endpoints, unused); ServeSimDevice.swift is Wavi's, the entry point the app calls
//   in place of the bindings.
// Files the app does not reach (ScreenRecorder, H264Encoder and the AVCC path, the Duo and Device Hub keyboard bridges)
// are kept, unmodified, on purpose: CaptureEngine and HIDInjector reference them, and trimming them would mean editing
// upstream's files, which then could no longer be compared with a new serve-sim release file by file.
// The private CoreSimulator and SimulatorKit frameworks are dlopen'd from the selected Xcode at run time
// (SimFrameworks.swift), never linked.
import PackageDescription

let package = Package(
  name: "ServeSim",
  platforms: [.macOS(.v14)],
  products: [.library(name: "ServeSim", targets: ["ServeSim"])],
  targets: [
    .target(name: "SimNativeSupport"),
    .target(name: "ServeSim", dependencies: ["SimNativeSupport"]),
  ],
  // Upstream builds these sources in Swift 5 mode (its Package.swift: their cross-queue captures are warnings there).
  swiftLanguageModes: [.v5]
)
