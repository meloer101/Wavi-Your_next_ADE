// The iOS 模拟器 view's streamer of one simulator (PRD F17): serve-sim's capture and HID compiled into the app
// (mac/Packages/ServeSim, `ServeSimDevice`), behind WaviCore's SimHelperHandle, so the view needs no Node.js. Its input
// channel reads the [tag][JSON] messages serve-sim's /ws takes, as its DeviceSession's handleHidMessage does
// (src/device-session.ts), in the order they were sent, and reports the orientation as that session's config message
// did. A device that shuts down ends the helper, as serve-sim's `--exit-on-simulator-shutdown` did.
import Foundation
import ServeSim
import WaviCore
import WaviKit

final class ServeSimHelper: SimHelperHandle, @unchecked Sendable {
  /// How often the device's state is read to notice that it shut down.
  static let shutdownPollMs = 1_000

  private let device: ServeSimDevice
  private let log: @Sendable (String) -> Void
  private let lock = NSLock()
  private var exited = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var watch: Task<Void, Never>?
  /// The orientation last set through the input (serve-sim's session starts at portrait too).
  private var orientation = SimOrientation.portrait

  private init(device: ServeSimDevice, log: @escaping @Sendable (String) -> Void) {
    self.device = device
    self.log = log
  }

  /// Starts capture and input for the booted device `udid`; throws when it cannot be read.
  static func start(udid: String, log: @escaping @Sendable (String) -> Void) async throws -> ServeSimHelper {
    let device = try await ServeSimDevice.start(udid: udid, log: log)
    let helper = ServeSimHelper(device: device, log: log)
    helper.watchShutdown()
    return helper
  }

  func openStream() -> any SimFrameSource { ServeSimStream(device) }

  func openSocket() -> any SimInputChannel { ServeSimInput(self) }

  func waitExit() async {
    await withCheckedContinuation { continuation in
      let done = lock.withLock {
        if !exited { waiters.append(continuation) }
        return exited
      }
      if done { continuation.resume() }
    }
  }

  func stop() async {
    let watch = lock.withLock { () -> Task<Void, Never>? in
      defer { self.watch = nil }
      return self.watch
    }
    watch?.cancel()
    await device.stop()
    markExited()
  }

  private func markExited() {
    let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      exited = true
      defer { waiters = [] }
      return waiters
    }
    for waiter in all { waiter.resume() }
  }

  private func watchShutdown() {
    let task = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(Self.shutdownPollMs))
        guard let self, !Task.isCancelled else { return }
        if !device.isBooted {
          log("simulator \(device.udid) shut down")
          await device.stop()
          markExited()
          return
        }
      }
    }
    lock.withLock { watch = task }
  }

  var currentOrientation: SimOrientation { lock.withLock { orientation } }

  /// One input message, as serve-sim's handleHidMessage reads it (the tags WaviKit's HidTag names); a message it would
  /// drop is dropped. Returns the new orientation when the device took one.
  fileprivate func handle(_ tag: UInt8, _ payload: OrderedJSON) async -> SimOrientation? {
    let m = payload.object
    switch tag {
    case HidTag.touch:
      guard let type = m?["type"]?.string, let x = m?["x"]?.number, let y = m?["y"]?.number else { return nil }
      await device.touch(type, x: x, y: y, edge: Int(m?["edge"]?.number ?? 0))
    case HidTag.button:
      guard let button = m?["button"]?.string else { return nil }
      await device.button(button)
    case HidTag.key:
      guard let type = m?["type"]?.string, let usage = m?["usage"]?.number else { return nil }
      await device.key(type, usage: Int(usage))
    case HidTag.orientation:
      guard let name = m?["orientation"]?.string, let value = Self.uiOrientation[name],
        let next = SimOrientation(rawValue: name), await device.orientation(value)
      else { return nil }
      lock.withLock { orientation = next }
      return next
    case HidTag.scroll:
      guard let dx = m?["dx"]?.number, let dy = m?["dy"]?.number else { return nil }
      await device.scroll(dx: dx, dy: dy, x: m?["x"]?.number, y: m?["y"]?.number)
    default: break
    }
    return nil
  }

  /// serve-sim's ORIENTATION_BY_NAME: UIDeviceOrientation values GraphicsServices accepts.
  private static let uiOrientation = [
    "portrait": 1, "portrait_upside_down": 2, "landscape_right": 3, "landscape_left": 4,
  ]
}

/// The device's JPEG frames for one reader, from a subscription that ends with `stop`.
private final class ServeSimStream: SimFrameSource, @unchecked Sendable {
  let events: AsyncStream<SimStreamEvent>
  private let continuation: AsyncStream<SimStreamEvent>.Continuation
  private let lock = NSLock()
  private var stopped = false
  private var unsubscribe: (@Sendable () async -> Void)?

  init(_ device: ServeSimDevice) {
    (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(4))
    let continuation = continuation
    Task { [self] in
      let unsubscribe = await device.subscribeJPEG { continuation.yield(.frame($0)) }
      let late = lock.withLock {
        if !stopped { self.unsubscribe = unsubscribe }
        return stopped
      }
      if late { await unsubscribe() }
    }
  }

  func stop() {
    let unsubscribe = lock.withLock { () -> (@Sendable () async -> Void)? in
      stopped = true
      defer { self.unsubscribe = nil }
      return self.unsubscribe
    }
    continuation.finish()
    if let unsubscribe { Task { await unsubscribe() } }
  }
}

/// One input channel: messages handled one after another; the orientation reported on open and after each change.
/// Messages still queued when the channel closes are dropped, not handled.
private final class ServeSimInput: SimInputChannel, @unchecked Sendable {
  let events: AsyncStream<SimSocketEvent>
  private let continuation: AsyncStream<SimSocketEvent>.Continuation
  private let inbox: AsyncStream<(UInt8, OrderedJSON)>.Continuation
  private let lock = NSLock()
  private var closed = false

  init(_ helper: ServeSimHelper) {
    (events, continuation) = AsyncStream.makeStream()
    let (messages, inbox) = AsyncStream<(UInt8, OrderedJSON)>.makeStream()
    self.inbox = inbox
    let continuation = continuation
    continuation.yield(.config(SimScreenConfig(orientation: helper.currentOrientation)))
    Task { [weak self] in
      for await (tag, payload) in messages {
        guard let self, !lock.withLock({ closed }) else { return }
        if let orientation = await helper.handle(tag, payload) {
          continuation.yield(.config(SimScreenConfig(orientation: orientation)))
        }
      }
    }
  }

  func send(_ tag: UInt8, _ payload: OrderedJSON) { inbox.yield((tag, payload)) }

  func close() {
    lock.withLock { closed = true }
    inbox.finish()
    continuation.finish()
  }
}
