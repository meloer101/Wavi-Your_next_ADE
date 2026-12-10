// Which simulators are streamed to which views (PRD F17 · iOS 模拟器), the port of src/main/simulator/session.ts. One
// SimDeviceSession per device: boots it when needed, owns its helper and input socket, reads frames only while some
// view shows it, and stops the helper a while after the last one stopped showing it. A simulator is never shut down
// here. Everything runs on SimulatorActor, which plays the TS's event loop: work between two awaits is never
// interleaved. The helper, stream, socket and timers are injected (SimulatorHostDeps), so tests drive it with fakes.
import Foundation
import WaviKit

@globalActor public actor SimulatorActor {
  public static let shared = SimulatorActor()
}

/// A view of one simulator. Called on SimulatorActor; keep it quick (hand the values on).
public protocol SimViewer: AnyObject, Sendable {
  func screen(_ screen: SimulatorScreen)
  func frame(_ jpeg: Data)
}

public struct SimulatorHostDeps: Sendable {
  public var listDevices: @Sendable () async throws -> [SimRuntimeGroup]?
  public var boot: @Sendable (String) async throws -> Void
  public var deviceHubHoldsInput: @Sendable (String) async -> Bool
  /// Starts the helper for a device, logging its stderr lines.
  public var startHelper: @Sendable (String, @escaping @Sendable (String) -> Void) async throws -> any SimHelperHandle
  /// `serve-sim repair-input`; false when it failed.
  public var repairInput: @Sendable (String) async -> Bool
  public var openStream: @Sendable (String) -> any SimFrameSource
  public var openSocket: @Sendable (String) -> any SimInputChannel
  /// How long a helper outlives the last view of its device.
  public var idleStopMs: Int
  /// The wait before a lost stream or socket is reconnected.
  public var reconnectMs: Int
  /// Waits `ms` milliseconds (throws when cancelled); tests give a manual clock.
  public var sleep: @Sendable (Int) async throws -> Void
  /// The language of the failures shown in the view.
  public var lang: @Sendable () -> Lang
  public var log: @Sendable (String) -> Void

  public init(
    listDevices: @escaping @Sendable () async throws -> [SimRuntimeGroup]?,
    boot: @escaping @Sendable (String) async throws -> Void,
    deviceHubHoldsInput: @escaping @Sendable (String) async -> Bool,
    startHelper: @escaping @Sendable (String, @escaping @Sendable (String) -> Void) async throws -> any SimHelperHandle,
    repairInput: @escaping @Sendable (String) async -> Bool,
    openStream: @escaping @Sendable (String) -> any SimFrameSource = { FrameStream(url: $0) },
    openSocket: @escaping @Sendable (String) -> any SimInputChannel = { InputSocket(url: $0) },
    idleStopMs: Int, reconnectMs: Int = 500,
    sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) },
    lang: @escaping @Sendable () -> Lang, log: @escaping @Sendable (String) -> Void
  ) {
    self.listDevices = listDevices
    self.boot = boot
    self.deviceHubHoldsInput = deviceHubHoldsInput
    self.startHelper = startHelper
    self.repairInput = repairInput
    self.openStream = openStream
    self.openSocket = openSocket
    self.idleStopMs = idleStopMs
    self.reconnectMs = reconnectMs
    self.sleep = sleep
    self.lang = lang
    self.log = log
  }

  /// The real thing: simctl through `devices`, serve-sim's `dist/serve-sim.js` at `serveSimPath` (the app bundle's copy)
  /// run by the Node.js `node` finds, looked up again for every start. Without a usable one a start fails with
  /// `SimulatorFailure.node` and a repair reports false.
  public static func live(
    serveSimPath: String, node: SimNodeLookup = SimNodeLookup(), devices: SimulatorDevices = SimulatorDevices(),
    idleStopMs: Int, lang: @escaping @Sendable () -> Lang, log: @escaping @Sendable (String) -> Void
  ) -> SimulatorHostDeps {
    SimulatorHostDeps(
      listDevices: { try await devices.list() },
      boot: { try await devices.boot($0) },
      deviceHubHoldsInput: { await devices.deviceHubHoldsInput($0) },
      startHelper: { udid, log in
        guard let runtime = await node.runtime(cliPath: serveSimPath) else { throw SimulatorStartFailure(.node) }
        return try await SimHelper.start(runtime, udid: udid, log: log)
      },
      repairInput: { udid in
        guard let runtime = await node.runtime(cliPath: serveSimPath) else { return false }
        return await SimHelper.repairInput(runtime, udid: udid)
      },
      idleStopMs: idleStopMs, lang: lang, log: log)
  }
}

/// Stream reconnects in a row without a frame before the device counts as gone.
private let maxStreamRetries = 5

/// A start failure with the copy the view shows.
private struct StartError: Error {
  var failure: SimulatorFailure
  var message: String
}

@SimulatorActor public final class SimDeviceSession {
  public let udid: String
  private let deps: SimulatorHostDeps
  private let onIdle: @SimulatorActor () -> Void
  private(set) var viewers: [any SimViewer] = []
  private var state: SimulatorScreen
  private var helper: (any SimHelperHandle)?
  private var socket: (any SimInputChannel)?
  private var stream: (any SimFrameSource)?
  private var lastFrame: Data?
  private var starting = false
  /// The helpers being stopped, one after another: a new helper for this device starts only once they are gone (a
  /// repair or a stop suspends while the old one dies, and an attach in that window must not start a second one).
  private var stopping: Task<Void, Never>?
  /// Bumped by every teardown: async work started before it is ignored when it lands.
  private var generation = 0
  private var streamRetries = 0
  private var idleTimer: Task<Void, Never>?

  init(udid: String, deps: SimulatorHostDeps, onIdle: @escaping @SimulatorActor () -> Void) {
    self.udid = udid
    self.deps = deps
    self.onIdle = onIdle
    state = SimulatorScreen(udid: udid, phase: .connecting, orientation: .portrait, inputBlocked: false, error: nil)
  }

  /// The device's state as its views see it.
  public var screen: SimulatorScreen { state }

  func attach(_ viewer: any SimViewer) {
    idleTimer?.cancel()
    idleTimer = nil
    if !viewers.contains(where: { $0 === viewer }) { viewers.append(viewer) }
    // Showing a failed device again is the retry.
    if state.phase == .failed {
      update {
        $0.phase = .connecting
        $0.error = nil
      }
    }
    viewer.screen(state)
    if let lastFrame, state.phase == .live { viewer.frame(lastFrame) }
    ensure()
  }

  func detach(_ viewer: any SimViewer) {
    guard let index = viewers.firstIndex(where: { $0 === viewer }) else { return }
    viewers.remove(at: index)
    syncStream()
    if viewers.isEmpty && idleTimer == nil {
      idleTimer = after(deps.idleStopMs) { [weak self] in self?.onIdle() }
    }
  }

  public func touch(_ touch: SimTouch) { socket?.send(HidTag.touch, SimWire.touchPayload(touch)) }

  public func scroll(_ scroll: SimScroll) { socket?.send(HidTag.scroll, SimWire.scrollPayload(scroll)) }

  /// A key of the HID keyboard page; usages outside 1...0xe7 are dropped.
  public func key(_ phase: SimKeyPhase, usage: Int) {
    guard SimKey.isUsage(usage) else { return }
    socket?.send(HidTag.key, SimWire.keyPayload(phase, usage: usage))
  }

  public func home() { socket?.send(HidTag.button, SimWire.homePayload) }

  public func rotate() { socket?.send(HidTag.orientation, SimWire.orientationPayload(state.orientation.rotatedRight)) }

  /// 修复输入: serve-sim repair-input, then (when it worked) a fresh helper, which reconnects its guest services.
  public func repairInput() async -> Bool {
    let ok = await deps.repairInput(udid)
    if ok {
      let helper = self.helper
      teardown()
      await retire(helper).value
      update {
        $0.phase = .connecting
        $0.error = nil
      }
      if !viewers.isEmpty { ensure() }
    }
    let blocked = await deps.deviceHubHoldsInput(udid)
    update { $0.inputBlocked = blocked }
    return ok
  }

  func dispose() async {
    idleTimer?.cancel()
    idleTimer = nil
    let helper = self.helper
    teardown()
    await retire(helper).value
  }

  private func update(_ patch: (inout SimulatorScreen) -> Void) {
    patch(&state)
    for viewer in viewers { viewer.screen(state) }
  }

  private func fail(_ failure: SimulatorFailure) {
    teardown()
    let text = failure.text(deps.lang())
    update {
      $0.phase = .failed
      $0.error = text
    }
  }

  /// Stops `helper` after the ones already stopping; the task ends once all of them are gone.
  @discardableResult
  private func retire(_ helper: (any SimHelperHandle)?) -> Task<Void, Never> {
    let previous = stopping
    let task = Task { @SimulatorActor in
      await previous?.value
      await helper?.stop()
    }
    stopping = task
    return task
  }

  /// Drops the connections (not the helper process: callers stop it when they mean to).
  private func teardown() {
    generation += 1
    stream?.stop()
    stream = nil
    socket?.close()
    socket = nil
    helper = nil
    lastFrame = nil
    starting = false
    streamRetries = 0
  }

  /// Runs `action` on this actor after `ms` milliseconds unless cancelled first.
  private func after(_ ms: Int, _ action: @escaping @SimulatorActor () -> Void) -> Task<Void, Never> {
    let sleep = deps.sleep
    return Task { @SimulatorActor in
      guard (try? await sleep(ms)) != nil, !Task.isCancelled else { return }
      action()
    }
  }

  private func ensure() {
    if starting || state.phase == .failed { return }
    if helper != nil { return syncStream() }
    starting = true
    let generation = generation
    Task { @SimulatorActor in
      do {
        try await start(generation)
      } catch {
        guard generation == self.generation else { return }
        let start =
          error as? StartError
          ?? (error as? SimulatorStartFailure).map { StartError(failure: $0.failure, message: $0.failure.text(.en)) }
        deps.log("[simulator] \(udid): \(start?.message ?? SimulatorError.message(of: error))")
        fail(start?.failure ?? .helper)
      }
    }
  }

  private func start(_ generation: Int) async throws {
    let devices = try await deps.listDevices()
    guard let device = devices.flatMap({ Simulator.findDevice($0, udid) }) else {
      throw StartError(failure: .missing, message: SimulatorFailure.missing.text(deps.lang()))
    }
    if device.state != .booted {
      update { $0.phase = .booting }
      do {
        try await deps.boot(udid)
      } catch {
        let copy = SimulatorFailure.boot.text(deps.lang())
        throw StartError(failure: .boot, message: "\(copy): \(SimulatorError.message(of: error))")
      }
      if generation != self.generation { return }
      update { $0.phase = .connecting }
    }
    // Not while an earlier helper of this device is still dying.
    // (A start that went stale meanwhile still goes on: the check after `startHelper` stops what it started.)
    await stopping?.value
    let log = deps.log
    let helper = try await deps.startHelper(udid) { line in log("[serve-sim] \(line)") }
    if generation != self.generation {
      retire(helper)
      return
    }
    self.helper = helper
    starting = false
    if helper.owned {
      Task { @SimulatorActor [weak self] in
        await helper.waitExit()
        if let self, self.helper === helper { fail(.stopped) }
      }
    }
    connectSocket(generation)
    let check = deps.deviceHubHoldsInput
    Task { @SimulatorActor [weak self, udid] in
      let blocked = await check(udid)
      if let self, generation == self.generation { update { $0.inputBlocked = blocked } }
    }
    syncStream()
  }

  private func connectSocket(_ generation: Int) {
    guard let helper else { return }
    let socket = deps.openSocket(helper.endpoints.wsUrl)
    self.socket = socket
    Task { @SimulatorActor [weak self] in
      for await event in socket.events {
        guard let self else { return }
        switch event {
        case .config(let config): update { $0.orientation = config.orientation }
        case .closed:
          guard generation == self.generation else { return }
          self.socket = nil
          _ = after(deps.reconnectMs) { [weak self] in
            guard let self, generation == self.generation, self.helper === helper else { return }
            connectSocket(generation)
          }
        }
      }
    }
  }

  /// Frames are read only while some view shows this device.
  private func syncStream() {
    guard !viewers.isEmpty, let helper else {
      stream?.stop()
      stream = nil
      return
    }
    if stream != nil { return }
    let generation = generation
    let stream = deps.openStream(helper.endpoints.streamUrl)
    self.stream = stream
    Task { @SimulatorActor [weak self] in
      for await event in stream.events {
        // Events a stopped stream had buffered are not this device's any more.
        guard let self, self.stream === stream else { return }
        switch event {
        case .frame(let jpeg): onFrame(jpeg)
        case .end(let reason): streamEnded(reason, generation)
        }
      }
    }
  }

  private func streamEnded(_ reason: String?, _ generation: Int) {
    guard generation == self.generation else { return }
    stream = nil
    streamRetries += 1
    if streamRetries > maxStreamRetries {
      deps.log("[simulator] \(udid): stream ended\(reason.map { ": \($0)" } ?? "")")
      let stale = helper
      fail(.stopped)
      retire(stale)
      return
    }
    _ = after(deps.reconnectMs) { [weak self] in
      guard let self, generation == self.generation else { return }
      syncStream()
    }
  }

  private func onFrame(_ jpeg: Data) {
    streamRetries = 0
    lastFrame = jpeg
    if state.phase != .live {
      update {
        $0.phase = .live
        $0.error = nil
      }
    }
    for viewer in viewers { viewer.frame(jpeg) }
  }
}

@SimulatorActor public final class SimulatorHost {
  private let deps: SimulatorHostDeps
  private var sessions: [String: SimDeviceSession] = [:]
  private var shown: [ObjectIdentifier: (viewer: any SimViewer, session: SimDeviceSession)] = [:]

  public init(deps: SimulatorHostDeps) {
    self.deps = deps
  }

  /// Shows `udid` in `viewer` (moving it off the device it showed before).
  public func show(_ viewer: any SimViewer, udid: String) {
    let key = ObjectIdentifier(viewer)
    if let previous = shown[key]?.session, previous.udid != udid { previous.detach(viewer) }
    let session =
      sessions[udid]
      ?? {
        let created = SimDeviceSession(udid: udid, deps: deps) { [weak self] in
          guard let self else { return }
          Task { await self.stop(udid) }
        }
        sessions[udid] = created
        return created
      }()
    shown[key] = (viewer, session)
    session.attach(viewer)
  }

  public func hide(_ viewer: any SimViewer) {
    let key = ObjectIdentifier(viewer)
    shown[key]?.session.detach(viewer)
    shown[key] = nil
  }

  /// The session `viewer` shows, for its input.
  public func of(_ viewer: any SimViewer) -> SimDeviceSession? { shown[ObjectIdentifier(viewer)]?.session }

  /// Stops every helper (app quit).
  public func stopAll() async {
    await withTaskGroup(of: Void.self) { group in
      for udid in sessions.keys { group.addTask { await self.stop(udid) } }
    }
  }

  private func stop(_ udid: String) async {
    guard let session = sessions.removeValue(forKey: udid) else { return }
    shown = shown.filter { $0.value.session !== session }
    await session.dispose()
  }
}
