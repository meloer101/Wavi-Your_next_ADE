// The app's one SimulatorService (PRD F17 · iOS 模拟器; src/main/simulator/index.ts): made on SimulatorActor the first
// time a window's view asks for it, with serve-sim from the bundle (`Contents/Resources/serve-sim`, copied by
// project.yml's "Bundle serve-sim" phase) run by the user's Node.js. Every helper stops at quit; a simulator itself is
// never shut down. In the preview the listing is fixed and no helper starts.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

final class Simulators: Sendable {
  private let userData: String
  private let deps: SimulatorHostDeps
  @SimulatorActor private var made: SimulatorService?

  init(userData: String, deps: SimulatorHostDeps) {
    self.userData = userData
    self.deps = deps
  }

  @SimulatorActor var service: SimulatorService {
    if let made { return made }
    let service = SimulatorService(userData: userData, deps: deps)
    made = service
    return service
  }

  /// Stops every helper of the service, if one was made.
  @SimulatorActor func stopAll() async { await made?.stopAll() }

  /// The bundled serve-sim CLI.
  static var serveSimPath: String {
    let resources = Bundle.main.resourcePath ?? ""
    return NodePath.join(resources, "serve-sim", "dist", "serve-sim.js")
  }

  /// SimulatorService.idleStopMs (isolated to SimulatorActor there): a helper stops a minute after its last view.
  static let idleStopMs = 60_000

  static var lang: Lang { Bundle.main.preferredLocalizations.first == "en" ? .en : .zh }

  /// The real thing: simctl, the bundled serve-sim on the login shell's `node`, `<profile>/simulator.json`.
  static func live(userData: String) -> Simulators {
    Simulators(
      userData: userData,
      deps: .live(
        serveSimPath: serveSimPath, idleStopMs: Simulators.idleStopMs, lang: { Simulators.lang },
        log: { print($0) }))
  }

  /// `-WaviPreview`: a fixed listing with nothing booted (选择设备, Figma 76D); a device chosen fails to connect.
  static func preview() -> Simulators {
    let groups = [
      SimRuntimeGroup(
        runtime: "iOS 26.3",
        devices: [
          SimDevice(
            udid: "6A1D0C52-7E1B-4C3A-9B0E-2F6E1B7A0C11", name: "iPhone 17 Pro", state: .shutdown, runtime: "iOS 26.3"),
          SimDevice(
            udid: "6A1D0C52-7E1B-4C3A-9B0E-2F6E1B7A0C12", name: "iPhone 17", state: .shutdown, runtime: "iOS 26.3"),
          SimDevice(
            udid: "6A1D0C52-7E1B-4C3A-9B0E-2F6E1B7A0C13", name: "iPhone Air", state: .shutdown, runtime: "iOS 26.3"),
        ]),
      SimRuntimeGroup(
        runtime: "iOS 18.6",
        devices: [
          SimDevice(
            udid: "6A1D0C52-7E1B-4C3A-9B0E-2F6E1B7A0C14", name: "iPhone 16 Pro", state: .shutdown, runtime: "iOS 18.6")
        ]),
    ]
    let userData = NodePath.join(NSTemporaryDirectory(), "wavi-preview-simulator")
    return Simulators(
      userData: userData,
      deps: SimulatorHostDeps(
        listDevices: { groups }, boot: { _ in }, deviceHubHoldsInput: { _ in false },
        startHelper: { _, _ in throw SimulatorStartFailure(.helper) }, repairInput: { _ in false },
        idleStopMs: Simulators.idleStopMs, lang: { Simulators.lang }, log: { print($0) }))
  }

  /// Stops every helper when the app quits (waits a second at most: SIGTERM goes out at once, and a helper whose
  /// parent is gone ends itself).
  func stopAllAtQuit() {
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [self] _ in
      let done = DispatchSemaphore(value: 0)
      Task.detached {
        await self.stopAll()
        done.signal()
      }
      _ = done.wait(timeout: .now() + 1)
    }
  }
}

extension EnvironmentValues {
  /// The app's simulators (set by WaviMacApp); nil in previews of single views.
  @Entry var simulators: Simulators? = nil
}
