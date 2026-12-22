// One window's iOS 模拟器 view (PRD F17; src/renderer/panels/simulator/SimulatorView.tsx): the listing, the chosen
// device, its state from the service and the window's SimulatorFeed. Frames flow only while the view is on screen and
// the window is neither minimised, hidden nor fully covered (Electron's visibilityState); the service stops the helper a minute after
// the last view of it went.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

@MainActor @Observable final class SimulatorPanelModel {
  enum Listing: Equatable {
    case loading
    case noXcode
    case devices([SimRuntimeGroup])
  }

  private(set) var listing: Listing = .loading
  private(set) var chosen: String?
  /// The state the service last sent (it may still be another device's: see `current`).
  private(set) var screen: SimulatorScreen?
  private(set) var repairing = false
  /// Bumped after every show: the screen takes the feed's fresh frame stream.
  private(set) var shows = 0

  @ObservationIgnored let feed = SimulatorFeed()
  @ObservationIgnored private var simulators: Simulators?
  @ObservationIgnored private var onScreen = false
  @ObservationIgnored private var windowShown = true
  /// The device the service shows in this feed, and the show it came from.
  @ObservationIgnored private var showing: (udid: String, attempt: Int)?
  /// Bumped by 重新连接 and by choosing a device: shows it again.
  @ObservationIgnored private var attempt = 0
  @ObservationIgnored private var screens: Task<Void, Never>?
  /// Service calls run one after another, in the order the view made them.
  @ObservationIgnored private var queue: Task<Void, Never>?
  /// Opens a URL (在 App Store 中打开); checks replace it.
  @ObservationIgnored var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

  var runtimes: [SimRuntimeGroup] {
    if case .devices(let runtimes) = listing { return runtimes }
    return []
  }

  var device: SimDevice? { Simulator.findDevice(runtimes, chosen) }

  /// The chosen device's state.
  var current: SimulatorScreen? { screen.flatMap { $0.udid == chosen ? $0 : nil } }

  var live: Bool { current?.phase == .live }

  /// The view appeared: lists the devices the first time and shows the chosen one.
  func appeared(_ simulators: Simulators?) {
    guard let simulators else { return }
    #if DEBUG
      SimulatorPanelCheck.model = self
    #endif
    self.simulators = simulators
    onScreen = true
    if screens == nil {
      let updates = feed.screens
      screens = Task { [weak self] in
        for await screen in updates { self?.screen = screen }
      }
    }
    if listing == .loading { load() } else { sync() }
  }

  func disappeared() {
    onScreen = false
    sync()
  }

  /// The window was minimised, fully covered or the app hidden (false), or came back.
  func windowShown(_ shown: Bool) {
    guard shown != windowShown else { return }
    windowShown = shown
    sync()
  }

  /// Lists the devices and opens on the remembered one while it is booted, else the first booted one, else none.
  func load() {
    guard let simulators else { return }
    Task {
      let result = await Self.list(simulators)
      switch result {
      case .noXcode: listing = .noXcode
      case .devices(let runtimes, let lastUdid):
        listing = .devices(runtimes)
        chosen = Simulator.initialDevice(runtimes, lastUdid: lastUdid)?.udid
      case nil:
        // simctl failed (the service logged why): an empty list, read again when the picker is used.
        listing = .devices([])
      }
      sync()
    }
  }

  /// Reads the list again (a device may have booted or been added since), keeping the chosen device.
  func refresh() {
    guard let simulators else { return }
    Task {
      switch await Self.list(simulators) {
      case .noXcode: listing = .noXcode
      case .devices(let runtimes, _): listing = .devices(runtimes)
      case nil: break
      }
    }
  }

  private static func list(_ simulators: Simulators) async -> SimulatorListing? {
    try? await Task { @SimulatorActor in try await simulators.service.list() }.value
  }

  func choose(_ udid: String) {
    guard udid != chosen else { return }
    screen = nil
    chosen = udid
    attempt += 1
    sync()
  }

  /// 重新连接: shows the device again.
  func reconnect() {
    attempt += 1
    sync()
  }

  func openXcodeInAppStore() {
    if let url = URL(string: Simulator.xcodeAppStoreURL) { openURL(url) }
  }

  /// Shows the chosen device while the view is visible, hides it otherwise.
  private func sync() {
    guard let simulators else { return }
    let wanted = onScreen && windowShown ? chosen : nil
    if let showing, showing.udid == wanted, showing.attempt == attempt { return }
    let feed = feed
    if let wanted {
      let again = showing?.udid == wanted
      showing = (wanted, attempt)
      enqueue { [weak self] in
        await Task { @SimulatorActor in
          let service = simulators.service
          if again { service.hide(feed) }
          service.show(feed, udid: wanted)
        }.value
        self?.shows += 1
      }
    } else if showing != nil {
      showing = nil
      enqueue { await Task { @SimulatorActor in simulators.service.hide(feed) }.value }
    }
  }

  private func enqueue(_ work: @escaping @MainActor () async -> Void) {
    let previous = queue
    queue = Task {
      await previous?.value
      await work()
    }
  }

  // MARK: Input (the screen and the toolbar's buttons)

  func touch(_ touch: SimTouch) { send { $0.touch($1, touch) } }

  func scroll(_ scroll: SimScroll) { send { $0.scroll($1, scroll) } }

  func key(_ phase: SimKeyPhase, usage: Int) { send { $0.key($1, phase, usage: usage) } }

  func home() { send { $0.home($1) } }

  func rotate() { send { $0.rotate($1) } }

  /// 修复输入.
  func repair() {
    guard let simulators, !repairing else { return }
    repairing = true
    let feed = feed
    Task {
      _ = await Task { @SimulatorActor in await simulators.service.repairInput(feed) }.value
      repairing = false
    }
  }

  private func send(_ action: @escaping @SimulatorActor (SimulatorService, SimulatorFeed) -> Void) {
    guard let simulators else { return }
    let feed = feed
    enqueue { await Task { @SimulatorActor in action(simulators.service, feed) }.value }
  }
}
