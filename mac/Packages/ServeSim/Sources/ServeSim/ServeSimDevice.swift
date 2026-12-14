// Wavi's, not upstream's: one simulator's screen and input in this process, in place of serve-sim's node-swift bindings
// (sim-module.swift's SimCapture / SimHID) and the parts of its DeviceSession (src/device-session.ts) the iOS 模拟器 view
// uses: capture started with a size subscription, JPEG frames per subscriber, and the HID calls its /ws handler makes
// with the latest screen size. Built on serve-sim 0.1.49's CaptureEngine and HIDInjector (Apache-2.0, LICENSE here).
import Foundation

public final class ServeSimDevice: @unchecked Sendable {
  public let udid: String
  private let engine: CaptureEngine
  private let injector = HIDInjector()
  private let lock = NSLock()
  private var width = 0
  private var height = 0
  private var unsubscribeSize: (@Sendable () async -> Void)?
  /// The CoreSimulator device, kept for its state (it follows the device as it boots and shuts down).
  private let device: NSObject

  private init(udid: String, device: NSObject) {
    self.udid = udid
    self.device = device
    engine = CaptureEngine(deviceUDID: udid)
  }

  /// Loads the simulator frameworks from the selected Xcode, starts the HID client and the capture of a booted device.
  /// Throws when the device is not found, its HID client cannot be made (serve-sim's DeviceSession would stream
  /// without input; here a screen that ignores every tap is a failed start, which the view offers to retry), it is not
  /// booted, or its framebuffer cannot be read. `log` gets the HID failure's reason.
  public static func start(udid: String, log: @escaping @Sendable (String) -> Void) async throws -> ServeSimDevice {
    SimFrameworks.load()
    guard let device = FrameCapture.findSimDevice(udid: udid) else {
      throw NSError(
        domain: "ServeSim", code: 1, userInfo: [NSLocalizedDescriptionKey: "Device \(udid) not found"])
    }
    let session = ServeSimDevice(udid: udid, device: device)
    do {
      // No Duo HID helper is bundled: an iPhone Duo's hinge and orientation commands report false.
      try await session.injector.setup(deviceUDID: udid, duoHelper: "")
    } catch {
      log("HID setup failed: \(error.localizedDescription)")
      throw error
    }
    do {
      try await session.engine.start()
    } catch {
      await session.injector.close()
      throw error
    }
    let unsubscribe = await session.engine.addSizeConsumer { [weak session] size in
      guard let session else { return }
      session.lock.withLock {
        session.width = Int(size.width)
        session.height = Int(size.height)
      }
    }
    session.lock.withLock { session.unsubscribeSize = unsubscribe }
    return session
  }

  /// Whether CoreSimulator still reports the device booted.
  public var isBooted: Bool { (device.value(forKey: "stateString") as? String) == "Booted" }

  /// JPEG frames of the screen until the returned function is called (a new subscriber gets a frame at once).
  public func subscribeJPEG(_ onFrame: @escaping @Sendable (Data) -> Void) async -> @Sendable () async -> Void {
    await engine.addMJPEGConsumer { _, data in onFrame(data) }
  }

  /// The screen's size once a frame has told it; nil before (touches and scrolls are dropped then).
  private var size: (Int, Int)? {
    lock.withLock { width > 0 && height > 0 ? (width, height) : nil }
  }

  /// `type` is begin / move / end; x and y are 0…1 of the device's portrait screen; `edge` an IndigoHIDEdge.
  public func touch(_ type: String, x: Double, y: Double, edge: Int) async {
    guard let (w, h) = size else { return }
    await injector.sendTouch(
      type: type, x: x, y: y, screenWidth: w, screenHeight: h, edge: UInt32(exactly: edge) ?? 0)
  }

  /// A named hardware button (home, …).
  public func button(_ name: String) async { await injector.sendButton(button: name, deviceUDID: udid) }

  /// `type` is down / up; `usage` a HID keyboard usage.
  public func key(_ type: String, usage: Int) async {
    await injector.sendKey(type: type, usage: UInt32(exactly: usage) ?? 0)
  }

  /// `dx` and `dy` are fractions of the screen; the anchor is 0…1 (the centre when nil).
  public func scroll(dx: Double, dy: Double, x: Double?, y: Double?) async {
    guard let (w, h) = size else { return }
    await injector.sendScroll(
      dx: dx * Double(w), dy: dy * Double(h), anchorX: x, anchorY: y, screenWidth: w, screenHeight: h)
  }

  /// A UIDeviceOrientation (1 portrait, 2 upside down, 3 landscape right, 4 landscape left); false when not sent.
  public func orientation(_ value: Int) async -> Bool {
    await injector.sendOrientation(orientation: UInt32(exactly: value) ?? 0)
  }

  /// Stops the capture and drops the HID client.
  public func stop() async {
    let unsubscribe = lock.withLock { () -> (@Sendable () async -> Void)? in
      defer { unsubscribeSize = nil }
      return unsubscribeSize
    }
    await unsubscribe?()
    await engine.stop()
    await injector.close()
  }
}
