// The simulator's system side on real processes and sockets, never a real simulator: a fake `xcrun` / `xcode-select`
// and a fake serve-sim helper (shell scripts in a temp folder, injected as the program paths), and a stand-in helper
// server on 127.0.0.1 that streams MJPEG over chunked HTTP and speaks the /ws protocol. Covers SimulatorDevices
// (devices.ts), SimHelper (helper.ts), FrameStream and InputSocket (stream.ts) and RememberedDevice (remembered.ts).
import CryptoKit
import Foundation
import Network
import Testing
import WaviKit

@testable import WaviCore

private let udid = "D08CB4F0-C5A9-47B3-B65E-B395108FF267"

private func tempDir() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-sim-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url.resolvingSymlinksInPath().path
}

private func script(_ path: String, _ body: String) throws {
  try ("#!/bin/sh\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
}

private func part(_ body: [UInt8]) -> [UInt8] {
  Array("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body + [13, 10]
}

/// A stand-in for serve-sim's server on 127.0.0.1: `…/stream.mjpeg` answers chunked MJPEG with `frames` (then ends
/// the body when `endStream`), `…/missing` answers 404, `…/ws` upgrades to a WebSocket that first sends a config
/// message and records the binary messages it gets.
final class HelperServer: @unchecked Sendable {
  let frames: [[UInt8]]
  let endStream: Bool
  private let listener: NWListener
  private let queue = DispatchQueue(label: "test.helper-server")
  private let lock = NSLock()
  private var gotMessages: [[UInt8]] = []
  private var sockets: [NWConnection] = []
  private(set) var port = 0

  var messages: [[UInt8]] { lock.withLock { gotMessages } }

  init(frames: [[UInt8]], endStream: Bool = false) async throws {
    self.frames = frames
    self.endStream = endStream
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
    let ready = AsyncStream<Int>.makeStream()
    listener.stateUpdateHandler = { state in
      if case .ready = state, let port = self.listener.port { ready.continuation.yield(Int(port.rawValue)) }
    }
    listener.start(queue: queue)
    for await port in ready.stream {
      self.port = port
      break
    }
  }

  func stop() {
    listener.cancel()
    for socket in lock.withLock({ sockets }) { socket.cancel() }
  }

  /// Closes every open WebSocket from the server's side.
  func dropSockets() {
    for socket in lock.withLock({ sockets }) { socket.cancel() }
  }

  private func accept(_ connection: NWConnection) {
    connection.start(queue: queue)
    readHead(connection, [])
  }

  private func readHead(_ connection: NWConnection, _ buffer: [UInt8]) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, complete, _ in
      let all = buffer + (data.map(Array.init) ?? [])
      guard let end = (0..<max(0, all.count - 3)).first(where: { all[$0..<$0 + 4] == [13, 10, 13, 10] }) else {
        if !complete { readHead(connection, all) }
        return
      }
      let head = String(decoding: all[..<end], as: UTF8.self)
      let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
      if path.hasSuffix("/stream.mjpeg") {
        var out = Array(
          "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\nTransfer-Encoding: chunked\r\n\r\n"
            .utf8)
        for frame in frames {
          let body = part(frame)
          out += Array(String(body.count, radix: 16).utf8) + [13, 10] + body + [13, 10]
        }
        if endStream { out += Array("0\r\n\r\n".utf8) }
        connection.send(
          content: Data(out),
          completion: .contentProcessed { _ in if self.endStream { connection.cancel() } })
      } else if path.hasSuffix("/ws"), let key = Self.header("sec-websocket-key", in: head) {
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
          .base64EncodedString()
        let reply =
          "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        let config = [0x82] + Array(#"{"width":1206,"height":2622,"orientation":"landscape_left"}"#.utf8)
        lock.withLock { sockets.append(connection) }
        connection.send(content: Data(Array(reply.utf8) + Self.frame(config)), completion: .idempotent)
        readFrames(connection, Array(all[(end + 4)...]))
      } else {
        connection.send(
          content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
          completion: .contentProcessed { _ in connection.cancel() })
      }
    }
  }

  private static func header(_ name: String, in head: String) -> String? {
    for line in head.components(separatedBy: "\r\n") {
      let parts = line.split(separator: ":", maxSplits: 1)
      if parts.count == 2, parts[0].lowercased() == name { return parts[1].trimmingCharacters(in: .whitespaces) }
    }
    return nil
  }

  /// An unmasked binary frame (server → client).
  private static func frame(_ payload: [UInt8]) -> [UInt8] {
    precondition(payload.count < 126)
    return [0x82, UInt8(payload.count)] + payload
  }

  /// Reads masked client frames, keeping binary payloads; a close frame ends the connection.
  private func readFrames(_ connection: NWConnection, _ buffer: [UInt8]) {
    var buffer = buffer
    while buffer.count >= 2 {
      let opcode = buffer[0] & 0x0F
      var length = Int(buffer[1] & 0x7F)
      var at = 2
      if length == 126 {
        guard buffer.count >= 4 else { break }
        length = Int(buffer[2]) << 8 | Int(buffer[3])
        at = 4
      } else if length == 127 {
        return connection.cancel()
      }
      guard buffer.count >= at + 4 + length else { break }
      let mask = Array(buffer[at..<at + 4])
      let payload = (0..<length).map { buffer[at + 4 + $0] ^ mask[$0 % 4] }
      buffer.removeFirst(at + 4 + length)
      if opcode == 0x8 { return connection.cancel() }
      if opcode == 0x2 { lock.withLock { gotMessages.append(payload) } }
    }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, complete, error in
      if complete || error != nil { return }
      readFrames(connection, buffer + (data.map(Array.init) ?? []))
    }
  }
}

@Suite(.serialized) struct SimulatorProcessTests {
  @Test func listsBootsAndChecksTheDeviceHubWithAFakeXcrun() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let listing =
      #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-3":[{"udid":"\#(udid)","name":"iPhone 17 Pro","state":"Booted"}]}}"#
    try listing.write(toFile: dir + "/listing.json", atomically: true, encoding: .utf8)
    try script(dir + "/xcode-select", #"echo /Applications/Xcode.app/Contents/Developer"#)
    try script(dir + "/no-xcode-select", "exit 2")
    try script(
      dir + "/xcrun",
      #"""
      echo "$*" >> "\#(dir)/calls"
      case "$*" in
        "simctl list devices available -j") cat "\#(dir)/listing.json" ;;
        "simctl bootstatus "*" -b") exit "${BOOT_EXIT:-0}" ;;
        "simctl spawn "*" notifyutil -g com.apple.coredevice.dtuhidd.active") printf '  com.apple.coredevice.dtuhidd.active %s\n' "${HUB:-0}" ;;
        *) exit 9 ;;
      esac
      """#)
    let env = ["PATH": "/usr/bin:/bin"]
    let devices = SimulatorDevices(xcrun: dir + "/xcrun", xcodeSelect: dir + "/xcode-select", env: env)
    #expect(try await devices.list() == Simulator.parseSimctlDevices(OrderedJSON.parse(listing)))
    try await devices.boot(udid)
    #expect(await devices.deviceHubHoldsInput(udid) == false)
    let blocked = SimulatorDevices(
      xcrun: dir + "/xcrun", xcodeSelect: dir + "/xcode-select", env: env.merging(["HUB": "1"]) { $1 })
    #expect(await blocked.deviceHubHoldsInput(udid) == true)
    let calls = try String(contentsOfFile: dir + "/calls", encoding: .utf8)
    #expect(
      calls == """
        simctl list devices available -j
        simctl bootstatus \(udid) -b
        simctl spawn \(udid) notifyutil -g com.apple.coredevice.dtuhidd.active
        simctl spawn \(udid) notifyutil -g com.apple.coredevice.dtuhidd.active

        """)

    let noXcode = SimulatorDevices(xcrun: dir + "/xcrun", xcodeSelect: dir + "/no-xcode-select", env: env)
    #expect(try await noXcode.list() == nil)
    let failingBoot = SimulatorDevices(
      xcrun: dir + "/xcrun", xcodeSelect: dir + "/xcode-select", env: env.merging(["BOOT_EXIT": "1"]) { $1 })
    await #expect(throws: SimulatorError.self) { try await failingBoot.boot(udid) }
    try "not json".write(toFile: dir + "/listing.json", atomically: true, encoding: .utf8)
    await #expect(throws: SimulatorError.self) { try await devices.list() }
    let noXcrun = SimulatorDevices(xcrun: dir + "/missing", xcodeSelect: dir + "/xcode-select", env: env)
    #expect(await noXcrun.deviceHubHoldsInput(udid) == false)
  }

  @Test func startsAHelperReadsItsFramesSendsInputAndStopsItsGroup() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let frameA: [UInt8] = [0xFF, 0xD8, 45, 45, 13, 10, 13, 10, 0xFF, 0xD9]
    let frameB = (0..<70_000).map { UInt8(($0 * 31) & 0xFF) }
    let server = try await HelperServer(frames: [frameA, frameB])
    defer { server.stop() }
    try script(
      dir + "/helper",
      #"""
      echo "$@" > "$TEST_DIR/args"
      echo "$ELECTRON_RUN_AS_NODE" > "$TEST_DIR/env"
      echo "serve-sim starting"
      echo "codesign_util: noise" >&2
      echo "listening" >&2
      trap 'touch "$TEST_DIR/term"; exit 0' TERM
      printf '{"streamUrl":"http://127.0.0.1:%s/helper/%s/stream.mjpeg","wsUrl":"ws://127.0.0.1:%s/helper/%s/ws","port":%s}\n' "$7" "$5" "$7" "$5" "$7"
      while :; do sleep 0.1; done
      """#)
    let runtime = SimHelperRuntime(
      execPath: dir + "/helper", cliPath: "/cli/serve-sim.js", env: ["PATH": "/usr/bin:/bin", "TEST_DIR": dir])
    let logs = Lines()
    let helper = try await SimHelper.start(runtime, udid: udid, port: server.port) { logs.add($0) }
    let base = "127.0.0.1:\(server.port)/helper/\(udid)"
    #expect(
      helper.endpoints
        == HelperEndpoints(streamUrl: "http://\(base)/stream.mjpeg", wsUrl: "ws://\(base)/ws", port: server.port))
    #expect(helper.owned)
    #expect(try String(contentsOfFile: dir + "/env", encoding: .utf8) == "1\n")
    let args = try String(contentsOfFile: dir + "/args", encoding: .utf8)
    #expect(
      args.hasSuffix(
        "/cli/serve-sim.js --no-preview \(udid) --port \(server.port) --host 127.0.0.1 --quiet --exit-on-simulator-shutdown\n"
      ))
    await eventually("the log line") { logs.all == ["listening"] }

    let stream = FrameStream(url: helper.endpoints.streamUrl)
    var events = stream.events.makeAsyncIterator()
    #expect(await events.next() == .frame(Data(frameA)))
    #expect(await events.next() == .frame(Data(frameB)))
    stream.stop()
    #expect(await events.next() == nil)

    let socket = InputSocket(url: helper.endpoints.wsUrl)
    var socketEvents = socket.events.makeAsyncIterator()
    #expect(await socketEvents.next() == .config(SimScreenConfig(orientation: .landscapeLeft)))
    await eventually("open") { socket.open }
    socket.send(HidTag.touch, SimWire.touchPayload(SimTouch(phase: .begin, x: 0.5, y: 0.25, edge: 0)!))
    await eventually("the touch arrived") { server.messages.count == 1 }
    #expect(
      server.messages == [
        SimWire.encodeHid(HidTag.touch, SimWire.touchPayload(SimTouch(phase: .begin, x: 0.5, y: 0.25, edge: 0)!))
      ])
    server.dropSockets()
    #expect(await socketEvents.next() == .closed)
    #expect(await socketEvents.next() == nil)
    socket.send(HidTag.button, SimWire.homePayload)
    await settle()
    #expect(server.messages.count == 1)

    await helper.stop()
    #expect(FileManager.default.fileExists(atPath: dir + "/term"))
  }

  @Test func aStreamEndsWithItsBodyAndFailsOnAnErrorOrNoServer() async throws {
    let server = try await HelperServer(frames: [[1, 2, 3]], endStream: true)
    defer { server.stop() }
    let stream = FrameStream(url: "http://127.0.0.1:\(server.port)/helper/\(udid)/stream.mjpeg")
    var events = stream.events.makeAsyncIterator()
    #expect(await events.next() == .frame(Data([1, 2, 3])))
    #expect(await events.next() == .end(nil))
    #expect(await events.next() == nil)

    let missingStream = FrameStream(url: "http://127.0.0.1:\(server.port)/missing")
    var missing = missingStream.events.makeAsyncIterator()
    #expect(await missing.next() == .end("stream answered 404"))

    let closedPort = try SimHelper.freePort()
    let refusedStream = FrameStream(url: "http://127.0.0.1:\(closedPort)/x")
    var refused = refusedStream.events.makeAsyncIterator()
    guard case .end(let reason)? = await refused.next() else {
      Issue.record("no end")
      return
    }
    #expect(reason != nil)

    let refusedSocket = InputSocket(url: "ws://127.0.0.1:\(closedPort)/ws")
    var socketEvents = refusedSocket.events.makeAsyncIterator()
    #expect(await socketEvents.next() == .closed)
  }

  @Test func aHelperThatExitsEarlyOrCannotStartFails() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try script(dir + "/exits", "echo 'first' >&2\necho 'boom' >&2\nexit 3")
    let runtime = SimHelperRuntime(execPath: dir + "/exits", cliPath: "/cli", env: ["PATH": "/usr/bin:/bin"])
    await #expect(throws: SimulatorError("serve-sim exited (3): boom")) {
      _ = try await SimHelper.start(runtime, udid: udid)
    }
    let missing = SimHelperRuntime(execPath: dir + "/none", cliPath: "/cli", env: ["PATH": "/usr/bin:/bin"])
    await #expect(throws: SimulatorError("spawn \(dir)/none ENOENT")) {
      _ = try await SimHelper.start(missing, udid: udid)
    }
    // Endpoints for another device are not this helper's.
    try script(
      dir + "/other",
      #"printf '{"streamUrl":"http://127.0.0.1:%s/x/stream","wsUrl":"ws://127.0.0.1:%s/x/ws","port":%s}\n' "$7" "$7" "$7""#
    )
    let other = SimHelperRuntime(execPath: dir + "/other", cliPath: "/cli", env: ["PATH": "/usr/bin:/bin"])
    await #expect(throws: SimulatorError("serve-sim exited (0): ")) { _ = try await SimHelper.start(other, udid: udid) }
  }

  // The fakes trap TERM before they print their line, which `start` waits for: no signal can come first.
  @Test func aServerItDoesNotOwnIsLeftAloneAndAStubbornOneIsKilled() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    // serve-sim found a server already streaming the device: it prints that server's URLs and exits.
    try script(
      dir + "/existing",
      #"""
      printf '{"streamUrl":"http://127.0.0.1:4321/helper/%s/stream.mjpeg","wsUrl":"ws://127.0.0.1:4321/helper/%s/ws","port":4321}\n' "$5" "$5"
      sleep 0.3
      """#)
    let existing = try await SimHelper.start(
      SimHelperRuntime(execPath: dir + "/existing", cliPath: "/cli", env: ["PATH": "/usr/bin:/bin"]), udid: udid,
      port: 4000)
    #expect(!existing.owned)
    #expect(existing.endpoints.port == 4321)
    await existing.stop()

    try script(
      dir + "/stubborn",
      #"""
      trap '' TERM
      printf '{"streamUrl":"http://127.0.0.1:%s/helper/%s/stream.mjpeg","wsUrl":"ws://127.0.0.1:%s/helper/%s/ws","port":%s}\n' "$7" "$5" "$7" "$5" "$7"
      while :; do sleep 0.1; done
      """#)
    let stubborn = try await SimHelper.start(
      SimHelperRuntime(execPath: dir + "/stubborn", cliPath: "/cli", env: ["PATH": "/usr/bin:/bin"]), udid: udid)
    let started = Date()
    await stubborn.stop()
    let took = Date().timeIntervalSince(started)
    #expect(took >= 2.5 && took < 10)
  }

  /// A fake `node` in `dir`: `--version` prints `version`; anything else plays the helper on the port it is given.
  private func fakeNode(_ dir: String, version: String) throws {
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try script(
      dir + "/node",
      #"""
      if [ "$1" = "--version" ]; then echo "\#(version)"; exit 0; fi
      trap 'exit 0' TERM
      printf '{"streamUrl":"http://127.0.0.1:%s/helper/%s/stream.mjpeg","wsUrl":"ws://127.0.0.1:%s/helper/%s/ws","port":%s}\n' "$7" "$5" "$7" "$5" "$7"
      while :; do sleep 0.1; done
      """#)
  }

  /// The live deps with `node` found on `loginPath` (or the environment's PATH when it gives none); simctl and the
  /// connections are fakes, so no real xcrun runs.
  @SimulatorActor private func host(_ fakes: Fakes, home: String, loginPath: String?, envPath: String) -> SimulatorHost
  {
    var deps = SimulatorHostDeps.live(
      serveSimPath: "/bundle/serve-sim.js",
      node: SimNodeLookup(environment: ["HOME": home, "PATH": envPath], loginPath: { loginPath }),
      idleStopMs: 60_000, lang: { .zh }, log: { _ in })
    let fake = fakes.deps()
    deps.listDevices = fake.listDevices
    deps.boot = fake.boot
    deps.deviceHubHoldsInput = fake.deviceHubHoldsInput
    deps.openStream = fake.openStream
    deps.openSocket = fake.openSocket
    return SimulatorHost(deps: deps)
  }

  @Test func theHelperRunsOnNode20OrLaterFromTheLoginPath() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try fakeNode(dir + "/v18", version: "v18.19.0")
    try fakeNode(dir + "/v20", version: "v20.11.1")
    try FileManager.default.createDirectory(atPath: dir + "/empty", withIntermediateDirectories: true)
    let needsNode = "需要 Node.js 20 或更新版本才能运行 iOS 模拟器"

    // Too old: found through the app's PATH when the login shell prints none.
    let old = Fakes()
    let oldHost = await host(old, home: dir, loginPath: nil, envPath: dir + "/v18")
    let a = TestViewer()
    await oldHost.show(a, udid: udid)
    await eventually("failed") { a.last?.phase == .failed }
    #expect(a.last?.error == needsNode)
    #expect(old.streams.isEmpty)

    // No node at all: the login PATH wins over the app's.
    let none = Fakes()
    let noneHost = await host(none, home: dir, loginPath: dir + "/empty", envPath: dir + "/v20")
    let b = TestViewer()
    await noneHost.show(b, udid: udid)
    await eventually("failed") { b.last?.phase == .failed }
    #expect(b.last?.error == needsNode)
    let repair = SimulatorHostDeps.live(
      serveSimPath: "/bundle/serve-sim.js",
      node: SimNodeLookup(environment: ["HOME": dir, "PATH": dir + "/empty"], loginPath: { nil }),
      idleStopMs: 60_000, lang: { .zh }, log: { _ in })
    #expect(await repair.repairInput(udid) == false)

    // Node 20: the helper starts and its stream is read.
    let fresh = Fakes()
    let freshHost = await host(fresh, home: dir, loginPath: dir + "/v20:/usr/bin:/bin", envPath: dir + "/empty")
    let c = TestViewer()
    await freshHost.show(c, udid: udid)
    await eventually("a stream") { fresh.streams.count == 1 }
    #expect(c.last?.phase == .connecting)
    await freshHost.stopAll()
  }

  @Test func repairInputRunsTheCLIAndReportsItsExit() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try script(dir + "/node", #"echo "$4 $5 $6 $ELECTRON_RUN_AS_NODE" > "$TEST_DIR/repair"; exit "${REPAIR_EXIT:-0}""#)
    let env = ["PATH": "/usr/bin:/bin", "TEST_DIR": dir]
    #expect(
      await SimHelper.repairInput(SimHelperRuntime(execPath: dir + "/node", cliPath: "/cli", env: env), udid: udid))
    #expect(try String(contentsOfFile: dir + "/repair", encoding: .utf8) == "repair-input -d \(udid) 1\n")
    let failing = SimHelperRuntime(
      execPath: dir + "/node", cliPath: "/cli", env: env.merging(["REPAIR_EXIT": "1"]) { $1 })
    #expect(await SimHelper.repairInput(failing, udid: udid) == false)
  }

  @Test func remembersTheLastDeviceInSimulatorJson() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let path = dir + "/profile/simulator.json"
    #expect(RememberedDevice(path: path).get() == nil)
    RememberedDevice(path: path).set(udid)
    #expect(try String(contentsOfFile: path, encoding: .utf8) == #"{"lastUdid":"\#(udid)"}"#)
    #expect(RememberedDevice(path: path).get() == udid)
    try "{broken".write(toFile: path, atomically: true, encoding: .utf8)
    #expect(RememberedDevice(path: path).get() == nil)
    try #"{"lastUdid":"../x"}"#.write(toFile: path, atomically: true, encoding: .utf8)
    #expect(RememberedDevice(path: path).get() == nil)
    // A folder in the way: the write fails, logged, and the device is still remembered for this run.
    try "file".write(toFile: dir + "/blocked", atomically: true, encoding: .utf8)
    let logs = Lines()
    let blocked = RememberedDevice(path: dir + "/blocked/simulator.json") { logs.add($0) }
    blocked.set(udid)
    #expect(blocked.get() == udid)
    #expect(logs.all.count == 1)
  }
}

/// Lines collected from another thread.
final class Lines: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  var all: [String] { lock.withLock { lines } }
  func add(_ line: String) { lock.withLock { lines.append(line) } }
}
