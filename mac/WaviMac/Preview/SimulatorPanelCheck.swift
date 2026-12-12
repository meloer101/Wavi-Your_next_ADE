// Debug builds only: `-WaviSimulatorPanelCheck <out.json>` with `-WaviPreview -WaviProfile <dir> -WaviInspector
// simulator` checks the right panel's iOS 模拟器 view, then quits (0 when every check passed). The app's simulators run
// on injected fakes: simctl's listing is fixed JSON, booting, the Device Hub check and 修复输入 are recorded, and each
// "helper" is an object whose frame stream and input socket the check drives. No real simulator is listed, booted or
// shut down. The profile's simulator.json remembers the iPhone 17 Pro (the caller writes it). The check sends frames
// and reads the drawn view's pixels, injects mouse and key events into the screen view and compares what reached the
// socket with Simulator's mapping, presses the header's actions through the model, hides and shows the view, covers
// and uncovers the window (a Debug occlusion override, as the run is in the background), boots a
// device, fails one for want of Node.js (the live start with an empty PATH), then lists nothing booted and no Xcode.
// Last, the bundled serve-sim is where SimulatorHostDeps.live runs it.
#if DEBUG
  import AppKit
  import ImageIO
  import UniformTypeIdentifiers
  import WaviCore
  import WaviKit

  @MainActor
  enum SimulatorPanelCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// What the view shows, as last drawn.
    struct Drawn: Equatable {
      var state = ""
      var picker = ""
      /// Each runtime's label, then its devices' names.
      var groups: [[String]] = []
      var notice = false
      /// The words over the empty screen (or of 需要 Xcode).
      var placeholder: [String] = []
      var live = false
    }

    static var drawn = Drawn()
    static weak var model: SimulatorPanelModel?
    static weak var surface: SimulatorScreenNSView?
    private static var scenario: Scenario?
    private static var simulators: Simulators?
    /// The occlusion the screen view reads in place of its window's (nil: the real one). The check runs in the
    /// background, so it starts visible and the occlusion step sets it.
    static var occlusionVisible: Bool?

    nonisolated static let u1 = "11111111-1111-4111-8111-111111111111"
    nonisolated static let u2 = "22222222-2222-4222-8222-222222222222"
    nonisolated static let u3 = "33333333-3333-4333-8333-333333333333"
    nonisolated static let u4 = "44444444-4444-4444-8444-444444444444"
    nonisolated static let u5 = "55555555-5555-4555-8555-555555555555"

    /// The check's simulators (fakes), when the check was asked for.
    static func simulatorsIfRequested(_ defaults: UserDefaults = .standard) -> Simulators? {
      guard defaults.string(forKey: "WaviSimulatorPanelCheck") != nil else { return nil }
      let scenario = Scenario()
      let simulators = Simulators(userData: AppProfile.dir, deps: scenario.deps())
      self.scenario = scenario
      self.simulators = simulators
      occlusionVisible = true
      return simulators
    }

    static func scheduleIfRequested(_ terminals: Terminals, _ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviSimulatorPanelCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        Task { @MainActor in
          let results = await run()
          await simulators?.stopAll()
          if case .ready(let daemon) = terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    // MARK: The run

    private static func run() async -> [Result] {
      guard let scenario, let simulators else {
        return [Result(check: "simulator", pass: false, detail: "no check simulators")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard
        await wait(ms: 15000, { model != nil && surface != nil && !scenario.streams(u1).isEmpty }),
        let model, let surface
      else {
        return [
          Result(
            check: "simulator", pass: false,
            detail: "the view did not show the remembered device (launch with -WaviPreview -WaviInspector simulator): "
              + "\(drawn), helpers \(scenario.started)")
        ]
      }

      // 1. The listing and the remembered device.
      let groups = [["iOS 26.3", "iPhone Air", "iPhone 17 Pro", "iPhone 17"], ["iOS 18.6", "iPhone 16 Pro"]]
      check(
        "选择设备 lists simctl's iOS simulators grouped by runtime, newest runtime first, in simctl's order",
        drawn.groups == groups, "drawn \(drawn.groups)")
      check(
        "the remembered booted device opens (not the first booted one), named with its runtime in the pop-up",
        model.chosen == u1 && drawn.picker == "iPhone 17 Pro · iOS 26.3" && scenario.started == [u1]
          && scenario.boots.isEmpty,
        "chosen \(model.chosen ?? "nil"), pop-up \(drawn.picker), helpers \(scenario.started), boots \(scenario.boots)")

      // 2. A frame reaches the view's pixels.
      let frame = jpeg(width: 120, height: 260, top: (1, 0, 0), bottom: (0, 0, 1))
      let drawnBefore = surface.framesDrawn
      scenario.streams(u1).last?.push(frame)
      let shown = await wait(ms: 5000) { surface.framesDrawn > drawnBefore && model.live && drawn.live }
      let rect = surface.drawn?.rect
      let top = rect.map { pixel(surface, $0, 0.5, 0.25) }
      let bottom = rect.map { pixel(surface, $0, 0.5, 0.75) }
      check(
        "a frame is drawn: the screen view shows its pixels upright, fitted to its shape",
        shown && top.map(isRed) == true && bottom.map(isBlue) == true
          && rect.map { abs($0.width / $0.height - 120.0 / 260) < 0.01 } == true,
        "drawn \(shown) (\(surface.framesDrawn)), top \(top.map(describe) ?? "-"), bottom "
          + "\(bottom.map(describe) ?? "-"), rect \(rect.map(describe) ?? "-")")
      check(
        "Device Hub holding the input shows its row with 修复输入", drawn.notice, "notice \(drawn.notice)")

      // 3. Mouse down / drag / up are touches at the mapped points; a drag off the screen is clamped to its edge.
      let socket = scenario.sockets(u1).last
      let sentBefore = socket?.sent.count ?? 0
      mouse(surface, .leftMouseDown, 0.25, 0.5)
      mouse(surface, .leftMouseDragged, 0.75, 0.25)
      mouse(surface, .leftMouseDragged, 1.3, 0.25)
      mouse(surface, .leftMouseUp, 1.3, 0.25)
      mouse(surface, .leftMouseDown, 0.5, 0.97)
      mouse(surface, .leftMouseUp, 0.5, 0.5)
      let expected: [Touch] = [
        Touch("begin", 0.25, 0.5, 0), Touch("move", 0.75, 0.25, 0), Touch("move", 1, 0.25, 0),
        Touch("end", 1, 0.25, 0), Touch("begin", 0.5, 0.97, SimEdge.bottom), Touch("end", 0.5, 0.5, SimEdge.bottom),
      ]
      _ = await wait(ms: 3000) { touches(socket, from: sentBefore).count >= expected.count }
      let sent = touches(socket, from: sentBefore)
      check(
        "mouse down / drag / up send touches at the screen's 0…1 points (a drag past the edge clamps, a press in the "
          + "home band is the bottom edge's swipe)",
        matches(sent, expected), "sent \(sent), expected \(expected)")

      // 4. Turned: the frame is shown turned and a tap maps back through the orientation.
      socket?.config(.landscapeRight)
      _ = await wait(ms: 3000) { surface.orientation == .landscapeRight }
      let turnedBefore = surface.framesDrawn
      scenario.streams(u1).last?.push(frame)
      _ = await wait(ms: 3000) { surface.framesDrawn > turnedBefore }
      let turned = surface.drawn
      let left = turned.map { pixel(surface, $0.rect, 0.25, 0.5) }
      let right = turned.map { pixel(surface, $0.rect, 0.75, 0.5) }
      let tapBefore = socket?.sent.count ?? 0
      mouse(surface, .leftMouseDown, 0.25, 0.5)
      mouse(surface, .leftMouseUp, 0.25, 0.5)
      let raw = Simulator.rawPoint(.landscapeRight, x: 0.25, y: 0.5)
      _ = await wait(ms: 3000) { touches(socket, from: tapBefore).count >= 2 }
      let tapped = touches(socket, from: tapBefore)
      check(
        "turned to landscape right: the portrait frame is drawn a quarter turn anticlockwise and a tap maps back "
          + "through rawPoint",
        turned?.input == .landscapeRight && left.map(isRed) == true && right.map(isBlue) == true
          && matches(tapped, [Touch("begin", raw.x, raw.y, 0), Touch("end", raw.x, raw.y, 0)]),
        "input \(turned.map { "\($0.input?.rawValue ?? "nil")" } ?? "-"), left \(left.map(describe) ?? "-"), right "
          + "\(right.map(describe) ?? "-"), sent \(tapped), expected (\(raw.x), \(raw.y))")
      socket?.config(.portrait)
      _ = await wait(ms: 3000) { surface.orientation == .portrait }
      let backBefore = surface.framesDrawn
      scenario.streams(u1).last?.push(frame)
      _ = await wait(ms: 3000) { surface.framesDrawn > backBefore }

      // 5. Keys while the screen has the keyboard: a press is one down and one up; shift is a key; ⌘ stays the Mac's.
      let keysBefore = socket?.sent.count ?? 0
      let firstResponder = surface.window?.firstResponder === surface
      key(surface, .keyDown, code: 0, chars: "a")
      key(surface, .keyDown, code: 0, chars: "a", repeating: true)
      key(surface, .keyUp, code: 0, chars: "a")
      key(surface, .flagsChanged, code: 56, flags: .shift)
      key(surface, .flagsChanged, code: 56)
      key(surface, .flagsChanged, code: 55, flags: .command)
      key(surface, .flagsChanged, code: 55)
      let keyExpected = [
        "{\"type\":\"down\",\"usage\":4}", "{\"type\":\"up\",\"usage\":4}", "{\"type\":\"down\",\"usage\":225}",
        "{\"type\":\"up\",\"usage\":225}",
      ]
      _ = await wait(ms: 3000) { payloads(socket, HidTag.key, from: keysBefore).count >= keyExpected.count }
      try? await Task.sleep(for: .milliseconds(200))
      let keys = payloads(socket, HidTag.key, from: keysBefore)
      check(
        "keys go to the device while the screen is first responder (a repeat is not sent again, ⌘ never)",
        firstResponder && keys == keyExpected, "first responder \(firstResponder), sent \(keys)")

      // 6. 主屏幕 and 旋转.
      let buttonsBefore = socket?.sent.count ?? 0
      model.home()
      model.rotate()
      _ = await wait(ms: 3000) { (socket?.sent.count ?? 0) >= buttonsBefore + 2 }
      let buttons = Array((socket?.sent ?? []).dropFirst(buttonsBefore))
      let buttonsExpected = [
        Sent(tag: HidTag.button, json: "{\"button\":\"home\"}"),
        Sent(tag: HidTag.orientation, json: "{\"orientation\":\"landscape_right\"}"),
      ]
      check(
        "主屏幕 sends the home button, 旋转 turns the device clockwise", buttons == buttonsExpected, "sent \(buttons)")

      // 7. 修复输入: repair-input, then a fresh helper; the row goes once the Device Hub no longer holds the input.
      scenario.hubHeld = false
      let firstHelper = scenario.helpers(u1).last
      model.repair()
      let repaired = await wait(ms: 5000) {
        scenario.repairs == [u1] && scenario.helpers(u1).count == 2 && !drawn.notice
      }
      let repairFrames = surface.framesDrawn
      scenario.streams(u1).last?.push(frame)
      let repairedLive = await wait(ms: 5000) { surface.framesDrawn > repairFrames && model.live }
      check(
        "修复输入 runs repair-input, starts a fresh helper and the Device Hub row goes",
        repaired && repairedLive && firstHelper?.stops == 1,
        "repairs \(scenario.repairs), helpers \(scenario.helpers(u1).count), notice \(drawn.notice), live "
          + "\(repairedLive), first helper stopped \(firstHelper?.stops ?? -1)")

      // 8. The helper exits: 模拟器已关闭 with 重新连接; 重新连接 starts it again.
      scenario.helpers(u1).last?.exit()
      let stoppedText = SimulatorFailure.stopped.text(Simulators.lang)
      let failed = await wait(ms: 5000) { drawn.placeholder == [stoppedText, "重新连接"] && surface.image == nil }
      model.reconnect()
      let restarted = await wait(ms: 5000) { scenario.helpers(u1).count == 3 }
      let reconnectFrames = surface.framesDrawn
      scenario.streams(u1).last?.push(frame)
      let reconnected = await wait(ms: 5000) { surface.framesDrawn > reconnectFrames && model.live }
      check(
        "a helper that exits shows 模拟器已关闭 · 重新连接 over the empty screen; 重新连接 starts a new one",
        failed && restarted && reconnected,
        "failed \(failed) (\(drawn.placeholder)), restarted \(restarted), live again \(reconnected)")

      // 9. Hidden: the frame stream stops and frames no longer reach the view; shown again, they do.
      let hiddenStream = scenario.streams(u1).last
      let hiddenFrames = surface.framesDrawn
      model.disappeared()
      let stopped = await wait(ms: 3000) { hiddenStream?.stopped == true && model.screen == nil }
      hiddenStream?.push(frame)
      try? await Task.sleep(for: .milliseconds(300))
      let noFrame = surface.framesDrawn == hiddenFrames
      let streamsBefore = scenario.streams(u1).count
      model.appeared(simulators)
      let reopened = await wait(ms: 3000) { scenario.streams(u1).count > streamsBefore }
      scenario.streams(u1).last?.push(frame)
      let resumed = await wait(ms: 3000) { surface.framesDrawn > hiddenFrames && model.live }
      check(
        "hiding the view stops its frame stream and no frame is drawn; showing it again reads frames again",
        stopped && noFrame && reopened && resumed,
        "stream stopped \(stopped), frames while hidden \(surface.framesDrawn - hiddenFrames - (resumed ? 1 : 0)), "
          + "reopened \(reopened), resumed \(resumed)")

      // 9b. The window fully covered (the occlusion notification's handler with a state without .visible): the
      // stream stops and no frame is drawn; visible again, frames come back.
      let coveredStream = scenario.streams(u1).last
      occlusionVisible = false
      surface.reportShown()
      let covered = await wait(ms: 3000) { coveredStream?.stopped == true && model.screen == nil }
      // Frames the previous step's show had in flight land first; counted from here on.
      try? await Task.sleep(for: .milliseconds(300))
      let coveredFrames = surface.framesDrawn
      coveredStream?.push(frame)
      try? await Task.sleep(for: .milliseconds(300))
      let noCoveredFrame = surface.framesDrawn == coveredFrames
      let coveredStreams = scenario.streams(u1).count
      occlusionVisible = true
      surface.reportShown()
      let uncovered = await wait(ms: 3000) { scenario.streams(u1).count > coveredStreams }
      scenario.streams(u1).last?.push(frame)
      let coveredResumed = await wait(ms: 3000) { surface.framesDrawn > coveredFrames && model.live }
      check(
        "a fully covered window (occlusionState without .visible) stops the frame stream and no frame is drawn; "
          + "visible again, frames resume",
        covered && noCoveredFrame && uncovered && coveredResumed,
        "stream stopped \(covered), no frame while covered \(noCoveredFrame), reopened \(uncovered), resumed "
          + "\(coveredResumed)")

      // 10. A device that is shut down boots first (正在启动), then streams; it becomes the remembered one.
      scenario.holdBoot = true
      let u1Stream = scenario.streams(u1).last
      model.choose(u2)
      let booting = await wait(ms: 5000) { scenario.boots == [u2] && drawn.placeholder == ["正在启动"] }
      scenario.holdBoot = false
      let u2Started = await wait(ms: 5000) { !scenario.streams(u2).isEmpty }
      let u2Frames = surface.framesDrawn
      scenario.streams(u2).last?.push(frame)
      let u2Live = await wait(ms: 5000) { surface.framesDrawn > u2Frames && model.live }
      let remembered =
        (try? String(contentsOfFile: NodePath.join(AppProfile.dir, "simulator.json"), encoding: .utf8))
        ?? ""
      check(
        "choosing a shut-down device boots it (正在启动), then streams it; it is remembered and the other stream stops",
        booting && u2Started && u2Live && drawn.picker == "iPhone 17 · iOS 26.3" && remembered.contains(u2)
          && u1Stream?.stopped == true,
        "booting \(booting), started \(u2Started), live \(u2Live), pop-up \(drawn.picker), simulator.json "
          + "\(remembered), previous stream stopped \(u1Stream?.stopped == true)")

      // 11. No Node.js 20: the live start fails with the service's reason.
      model.choose(u3)
      let nodeText = SimulatorFailure.node.text(Simulators.lang)
      let noNode = await wait(ms: 10000) { drawn.placeholder == [nodeText, "重新连接"] }
      check(
        "without Node.js 20 on the login PATH the device shows the service's reason (需要 Node.js 20 …) · 重新连接",
        noNode && nodeText.contains("Node.js 20"), "drawn \(drawn.placeholder), reason \(nodeText)")

      // 12. Nothing booted: 选择设备 with the list, nothing shown.
      scenario.listing = .noneBooted
      model.load()
      let listed = await wait(ms: 5000) { drawn.state == "list" && drawn.picker == "选择设备" }
      check(
        "with nothing booted the view opens on 选择设备: the devices by runtime, nothing streamed",
        listed && drawn.groups == groups && model.chosen == nil,
        "state \(drawn.state), pop-up \(drawn.picker), groups \(drawn.groups)")

      // 13. No Xcode: 需要 Xcode · 在 App Store 中打开 opens Xcode's App Store page.
      scenario.listing = .noXcode
      model.load()
      let noXcode = await wait(ms: 5000) { drawn.state == "noXcode" }
      var opened: URL?
      model.openURL = { opened = $0 }
      model.openXcodeInAppStore()
      check(
        "without Xcode the view shows 需要 Xcode · 在 App Store 中打开, which opens Xcode's App Store page",
        noXcode && drawn.placeholder == ["需要 Xcode", "在 App Store 中打开"]
          && opened?.absoluteString == Simulator.xcodeAppStoreURL,
        "state \(drawn.state), drawn \(drawn.placeholder), opened \(opened?.absoluteString ?? "nil")")

      // 14. The bundled serve-sim.
      check(
        "the app bundles serve-sim where SimulatorHostDeps.live runs it", bundled().isEmpty,
        bundled().joined(separator: "; "))
      model.disappeared()
      return results
    }

    // MARK: Fakes

    final class Scenario: @unchecked Sendable {
      enum Listing { case normal, noneBooted, noXcode }

      private let lock = NSLock()
      private var _listing = Listing.normal
      private var _hubHeld = true
      private var _holdBoot = false
      private var _boots: [String] = []
      private var _repairs: [String] = []
      private var _started: [String] = []
      private var _helpers: [String: [CheckHelper]] = [:]
      private var _streams: [String: [CheckStream]] = [:]
      private var _sockets: [String: [CheckSocket]] = [:]

      var listing: Listing {
        get { lock.withLock { _listing } }
        set { lock.withLock { _listing = newValue } }
      }
      var hubHeld: Bool {
        get { lock.withLock { _hubHeld } }
        set { lock.withLock { _hubHeld = newValue } }
      }
      var holdBoot: Bool {
        get { lock.withLock { _holdBoot } }
        set { lock.withLock { _holdBoot = newValue } }
      }
      var boots: [String] { lock.withLock { _boots } }
      var repairs: [String] { lock.withLock { _repairs } }
      var started: [String] { lock.withLock { _started } }
      func helpers(_ udid: String) -> [CheckHelper] { lock.withLock { _helpers[udid] ?? [] } }
      func streams(_ udid: String) -> [CheckStream] { lock.withLock { _streams[udid] ?? [] } }
      func sockets(_ udid: String) -> [CheckSocket] { lock.withLock { _sockets[udid] ?? [] } }

      /// simctl's JSON: iOS 18.6 before iOS 26.3 and a watchOS runtime, as simctl may print them.
      func simctl() -> String {
        let listing = self.listing
        func state(_ booted: Bool) -> String { booted && listing == .normal ? "Booted" : "Shutdown" }
        func device(_ udid: String, _ name: String, _ booted: Bool) -> String {
          "{\"udid\":\"\(udid)\",\"name\":\"\(name)\",\"state\":\"\(state(booted))\",\"isAvailable\":true}"
        }
        return """
          {"devices":{\
          "com.apple.CoreSimulator.SimRuntime.iOS-18-6":[\(device(u3, "iPhone 16 Pro", true))],\
          "com.apple.CoreSimulator.SimRuntime.iOS-26-3":[\(device(u4, "iPhone Air", true)),\
          \(device(u1, "iPhone 17 Pro", true)),\(device(u2, "iPhone 17", false))],\
          "com.apple.CoreSimulator.SimRuntime.watchOS-26-0":[\(device(u5, "Apple Watch", true))]}}
          """
      }

      func deps() -> SimulatorHostDeps {
        // The live start for the iPhone 16 Pro, on a PATH with no node.
        let empty = NodePath.join(NSTemporaryDirectory(), "wavi-simulator-check-no-node")
        let noNode = SimulatorHostDeps.live(
          serveSimPath: Simulators.serveSimPath,
          node: SimNodeLookup(environment: ["PATH": empty, "HOME": NSHomeDirectory()], loginPath: { empty }),
          idleStopMs: Simulators.idleStopMs, lang: { Simulators.lang }, log: { print($0) })
        return SimulatorHostDeps(
          listDevices: { [self] in
            self.listing == .noXcode ? nil : Simulator.parseSimctlDevices(OrderedJSON.parse(self.simctl()))
          },
          boot: { [self] udid in
            lock.withLock { _boots.append(udid) }
            while self.holdBoot { try await Task.sleep(for: .milliseconds(20)) }
          },
          deviceHubHoldsInput: { [self] _ in self.hubHeld },
          startHelper: { [self] udid, log in
            if udid == u3 { return try await noNode.startHelper(udid, log) }
            let helper = lock.withLock {
              _started.append(udid)
              let helper = CheckHelper(udid: udid, n: (_helpers[udid] ?? []).count)
              _helpers[udid, default: []].append(helper)
              return helper
            }
            return helper
          },
          repairInput: { [self] udid in
            lock.withLock { _repairs.append(udid) }
            return true
          },
          openStream: { [self] url in
            let stream = CheckStream()
            lock.withLock { _streams[Self.udid(url), default: []].append(stream) }
            return stream
          },
          openSocket: { [self] url in
            let socket = CheckSocket()
            lock.withLock { _sockets[Self.udid(url), default: []].append(socket) }
            return socket
          },
          idleStopMs: Simulators.idleStopMs, lang: { Simulators.lang }, log: { print($0) })
      }

      private static func udid(_ url: String) -> String {
        url.split(separator: "/").dropFirst().first.map(String.init) ?? ""
      }
    }

    final class CheckHelper: SimHelperHandle, @unchecked Sendable {
      let endpoints: HelperEndpoints
      let owned = true
      private let lock = NSLock()
      private var exited = false
      private var waiters: [CheckedContinuation<Void, Never>] = []
      private var _stops = 0

      init(udid: String, n: Int) {
        endpoints = HelperEndpoints(streamUrl: "check:/\(udid)/stream/\(n)", wsUrl: "check:/\(udid)/ws/\(n)", port: 1)
      }

      var stops: Int { lock.withLock { _stops } }

      func exit() {
        let all: [CheckedContinuation<Void, Never>] = lock.withLock {
          exited = true
          defer { waiters = [] }
          return waiters
        }
        for waiter in all { waiter.resume() }
      }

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
        lock.withLock { _stops += 1 }
        exit()
      }
    }

    final class CheckStream: SimFrameSource, @unchecked Sendable {
      let events: AsyncStream<SimStreamEvent>
      private let continuation: AsyncStream<SimStreamEvent>.Continuation
      private let lock = NSLock()
      private var _stopped = false

      init() { (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(4)) }

      var stopped: Bool { lock.withLock { _stopped } }

      func push(_ jpeg: Data) {
        if !stopped { continuation.yield(.frame(jpeg)) }
      }

      func stop() {
        lock.withLock { _stopped = true }
        continuation.finish()
      }
    }

    struct Sent: Equatable, CustomStringConvertible {
      let tag: UInt8
      let json: String
      var description: String { "\(tag):\(json)" }
    }

    final class CheckSocket: SimInputChannel, @unchecked Sendable {
      let events: AsyncStream<SimSocketEvent>
      private let continuation: AsyncStream<SimSocketEvent>.Continuation
      private let lock = NSLock()
      private var _sent: [Sent] = []

      init() { (events, continuation) = AsyncStream.makeStream() }

      var sent: [Sent] { lock.withLock { _sent } }

      func send(_ tag: UInt8, _ payload: OrderedJSON) {
        lock.withLock { _sent.append(Sent(tag: tag, json: payload.stringify())) }
      }

      func config(_ orientation: SimOrientation) {
        continuation.yield(.config(SimScreenConfig(orientation: orientation)))
      }

      func close() { continuation.finish() }
    }

    // MARK: Helpers

    struct Touch: CustomStringConvertible {
      let phase: String
      let x: Double
      let y: Double
      let edge: Int
      init(_ phase: String, _ x: Double, _ y: Double, _ edge: Int) {
        self.phase = phase
        self.x = x
        self.y = y
        self.edge = edge
      }
      var description: String { "\(phase)(\(x), \(y)\(edge != 0 ? ", edge \(edge)" : ""))" }
    }

    private static func touches(_ socket: CheckSocket?, from start: Int) -> [Touch] {
      (socket?.sent ?? []).dropFirst(start).filter { $0.tag == HidTag.touch }.compactMap { sent in
        guard let object = OrderedJSON.parse(sent.json)?.object, let phase = object["type"]?.string,
          let x = object["x"]?.number, let y = object["y"]?.number
        else { return nil }
        return Touch(phase, x, y, Int(object["edge"]?.number ?? 0))
      }
    }

    private static func payloads(_ socket: CheckSocket?, _ tag: UInt8, from start: Int) -> [String] {
      (socket?.sent ?? []).dropFirst(start).filter { $0.tag == tag }.map(\.json)
    }

    private static func matches(_ sent: [Touch], _ expected: [Touch]) -> Bool {
      sent.count == expected.count
        && zip(sent, expected).allSatisfy {
          $0.phase == $1.phase && abs($0.x - $1.x) < 1e-3 && abs($0.y - $1.y) < 1e-3 && $0.edge == $1.edge
        }
    }

    /// A mouse event at a point of the drawn screen (0…1 of it, past 1 for outside), sent to the view.
    private static func mouse(_ view: SimulatorScreenNSView, _ type: NSEvent.EventType, _ x: Double, _ y: Double) {
      guard let rect = view.drawn?.rect, let window = view.window else { return }
      let point = view.convert(
        CGPoint(x: rect.x + x * rect.width, y: rect.y + y * rect.height), to: nil)
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .leftMouseUp ? 0 : 1)
      else { return }
      switch type {
      case .leftMouseDown: view.mouseDown(with: event)
      case .leftMouseDragged: view.mouseDragged(with: event)
      default: view.mouseUp(with: event)
      }
    }

    private static func key(
      _ view: SimulatorScreenNSView, _ type: NSEvent.EventType, code: UInt16, chars: String = "",
      flags: NSEvent.ModifierFlags = [], repeating: Bool = false
    ) {
      guard
        let window = view.window,
        let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
          isARepeat: repeating, keyCode: code)
      else { return }
      switch type {
      case .keyDown: view.keyDown(with: event)
      case .keyUp: view.keyUp(with: event)
      default: view.flagsChanged(with: event)
      }
    }

    private typealias RGB = (r: Double, g: Double, b: Double)

    /// The view's drawn colour at a point of the screen rect (0…1 of it).
    private static func pixel(_ view: NSView, _ rect: SimRect, _ x: Double, _ y: Double) -> RGB {
      guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return (-1, -1, -1) }
      view.cacheDisplay(in: view.bounds, to: rep)
      let scale = Double(rep.pixelsWide) / view.bounds.width
      let px = Int((rect.x + x * rect.width) * scale)
      let py = Int((rect.y + y * rect.height) * scale)
      guard let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { return (-1, -1, -1) }
      return (color.redComponent, color.greenComponent, color.blueComponent)
    }

    private static func isRed(_ c: RGB) -> Bool { c.r > 0.7 && c.g < 0.3 && c.b < 0.3 }
    private static func isBlue(_ c: RGB) -> Bool { c.b > 0.7 && c.r < 0.3 && c.g < 0.3 }
    private static func describe(_ c: RGB) -> String { String(format: "rgb(%.2f, %.2f, %.2f)", c.r, c.g, c.b) }
    private static func describe(_ r: SimRect) -> String {
      String(format: "%.1f,%.1f %.1f×%.1f", r.x, r.y, r.width, r.height)
    }

    /// A JPEG of two colour bands, `top` over `bottom`.
    private static func jpeg(width: Int, height: Int, top: RGB, bottom: RGB) -> Data {
      let data = NSMutableData()
      guard
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
      else { return Data() }
      // CoreGraphics' origin is the bottom left.
      context.setFillColor(CGColor(srgbRed: bottom.r, green: bottom.g, blue: bottom.b, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
      context.setFillColor(CGColor(srgbRed: top.r, green: top.g, blue: top.b, alpha: 1))
      context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
      guard let image = context.makeImage() else { return Data() }
      CGImageDestinationAddImage(destination, image, nil)
      CGImageDestinationFinalize(destination)
      return data as Data
    }

    /// What is missing of the bundled serve-sim (empty when nothing is).
    private static func bundled() -> [String] {
      let cli = Simulators.serveSimPath
      let root = ((cli as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
      let files = FileManager.default
      var missing: [String] = []
      for file in ["package.json", "dist/serve-sim.js", "node_modules/ws/package.json", "node_modules/ws/wrapper.mjs"]
      where !files.fileExists(atPath: NodePath.join(root, file)) {
        missing.append("no \(file)")
      }
      let addon = NodePath.join(root, "dist/native/serve-sim-native.node")
      let magic = (try? FileHandle(forReadingFrom: URL(fileURLWithPath: addon)).readData(ofLength: 4)) ?? Data()
      // A universal (fat) Mach-O.
      if magic != Data([0xCA, 0xFE, 0xBA, 0xBE]) {
        missing.append("dist/native/serve-sim-native.node is not a fat Mach-O")
      }
      for tool in [
        "dist/simduo/serve-sim-duo-hid", "dist/simduo/serve-sim-duo-render", "dist/simcam/serve-sim-camera-helper",
        "dist/simax/serve-sim-ax-settings",
      ] where !files.isExecutableFile(atPath: NodePath.join(root, tool)) {
        missing.append("\(tool) not executable")
      }
      return missing
    }

    private static func wait(ms: Int, _ condition: () -> Bool) async -> Bool {
      let deadline = Date().addingTimeInterval(Double(ms) / 1000)
      while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
      }
      return condition()
    }
  }
#endif
