// The iOS 模拟器 view's system side (PRD F17 · Figma 76C / 76D), the port of src/main/simulator/index.ts without its
// IPC and of remembered.ts: the listing, the remembered device, one SimulatorFeed per window (its frames as an
// AsyncStream, newest first: a newer frame replaces one the view has not taken yet, as the TS's one-in-flight
// MessagePort does) and the input, checked as the TS checks IPC payloads. Opening Xcode's App Store page
// (`Simulator.xcodeAppStoreURL`) is the app's.
import Foundation
import WaviKit

/// The simulator the view showed last, kept in `<userData>/simulator.json` so the view comes back to it.
public final class RememberedDevice: @unchecked Sendable {
  private let path: String
  private let log: @Sendable (String) -> Void
  private let lock = NSLock()
  private var loaded = false
  private var udid: String?

  public init(path: String, log: @escaping @Sendable (String) -> Void = { _ in }) {
    self.path = path
    self.log = log
  }

  public func get() -> String? {
    lock.lock()
    defer { lock.unlock() }
    return current()
  }

  private func current() -> String? {
    if !loaded {
      loaded = true
      // Missing or corrupt: nothing remembered.
      udid = SimHelperLaunch.sanitizeLastUdid((try? AtomicFile.read(path)).flatMap { $0 }.flatMap(OrderedJSON.parse))
    }
    return udid
  }

  public func set(_ udid: String) {
    lock.lock()
    defer { lock.unlock() }
    if current() == udid { return }
    self.udid = udid
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(OrderedJSON.object(JSONObject([("lastUdid", .string(udid))])).stringify(), to: path)
    } catch {
      log("[simulator] could not save simulator.json \(error)")
    }
  }
}

/// One window's simulator view: the shown device's state and its frames.
public final class SimulatorFeed: SimViewer, @unchecked Sendable {
  /// The shown device's state (nil once nothing is shown). The newest state is kept for a slow reader.
  public let screens: AsyncStream<SimulatorScreen?>
  private let screenContinuation: AsyncStream<SimulatorScreen?>.Continuation
  private let lock = NSLock()
  private var framesStream: AsyncStream<Data>?
  private var frameContinuation: AsyncStream<Data>.Continuation?

  public init() {
    (screens, screenContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  /// The frames of the current show: a fresh stream every show, finished when the view hides or shows another
  /// device. Holds only the newest frame the reader has not taken.
  public var frames: AsyncStream<Data> {
    lock.lock()
    defer { lock.unlock() }
    if let framesStream { return framesStream }
    // Nothing shown: a stream that has already ended.
    let (stream, continuation) = AsyncStream<Data>.makeStream()
    continuation.finish()
    return stream
  }

  /// A fresh frame stream (every show); the previous one ends with whatever it had queued.
  func open() {
    let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(1))
    lock.lock()
    let previous = frameContinuation
    framesStream = stream
    frameContinuation = continuation
    lock.unlock()
    previous?.finish()
  }

  func close() {
    lock.lock()
    let previous = frameContinuation
    framesStream = nil
    frameContinuation = nil
    lock.unlock()
    previous?.finish()
  }

  public func screen(_ screen: SimulatorScreen) { screenContinuation.yield(screen) }

  func cleared() { screenContinuation.yield(nil) }

  public func frame(_ jpeg: Data) {
    lock.lock()
    let continuation = frameContinuation
    lock.unlock()
    continuation?.yield(jpeg)
  }
}

@SimulatorActor public final class SimulatorService {
  /// A helper stops this long after the last window stopped showing its device.
  public static let idleStopMs = 60_000

  private let remembered: RememberedDevice
  private let host: SimulatorHost
  private let listDevices: @Sendable () async throws -> [SimRuntimeGroup]?
  private let log: @Sendable (String) -> Void

  public init(
    userData: String, deps: SimulatorHostDeps
  ) {
    remembered = RememberedDevice(path: NodePath.join(userData, "simulator.json"), log: deps.log)
    host = SimulatorHost(deps: deps)
    listDevices = deps.listDevices
    log = deps.log
  }

  /// Available iOS simulators and the last one the view showed; `.noXcode` when `xcrun simctl` cannot run. Throws when
  /// simctl fails with Xcode there (logged).
  public func list() async throws -> SimulatorListing {
    let runtimes: [SimRuntimeGroup]?
    do {
      runtimes = try await listDevices()
    } catch {
      log("[simulator] simctl list: \(SimulatorError.message(of: error))")
      throw error
    }
    guard let runtimes else { return .noXcode }
    return .devices(runtimes: runtimes, lastUdid: remembered.get())
  }

  /// Shows `udid` in `feed`: boots it when it is not booted, starts its helper and sends frames to a fresh
  /// `feed.frames`. Remembered as the last device. Anything but a udid is dropped (logged).
  public func show(_ feed: SimulatorFeed, udid: String) {
    guard Simulator.isUdid(udid) else { return log("[simulator] show: not a simulator udid") }
    remembered.set(udid)
    feed.open()
    host.show(feed, udid: udid)
  }

  /// The view closed or the window was hidden: no more frames (the helper stops a minute later).
  public func hide(_ feed: SimulatorFeed) {
    host.hide(feed)
    feed.close()
    feed.cleared()
  }

  public func touch(_ feed: SimulatorFeed, _ touch: SimTouch) { host.of(feed)?.touch(touch) }

  public func scroll(_ feed: SimulatorFeed, _ scroll: SimScroll) { host.of(feed)?.scroll(scroll) }

  /// A key of the HID keyboard page; a usage outside 1...0xe7 is dropped (logged).
  public func key(_ feed: SimulatorFeed, _ phase: SimKeyPhase, usage: Int) {
    guard SimKey.isUsage(usage) else { return log("[simulator] key: bad HID usage") }
    host.of(feed)?.key(phase, usage: usage)
  }

  public func home(_ feed: SimulatorFeed) { host.of(feed)?.home() }

  /// Turns the device clockwise.
  public func rotate(_ feed: SimulatorFeed) { host.of(feed)?.rotate() }

  /// 修复输入 (restarts SpringBoard, closing running apps); false when it failed or nothing is shown.
  public func repairInput(_ feed: SimulatorFeed) async -> Bool {
    guard let session = host.of(feed) else { return false }
    return await session.repairInput()
  }

  /// Stops every helper (app quit).
  public func stopAll() async { await host.stopAll() }
}
