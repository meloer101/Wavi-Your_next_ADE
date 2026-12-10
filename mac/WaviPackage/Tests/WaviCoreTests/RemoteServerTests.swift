// The phone server end to end (PRD F22, server.test.ts): a real listener on 127.0.0.1 at a free port and a WebSocket
// client in the test playing the phone — pairing by scanned and by typed code (the PAKE), the challenge, encrypted
// requests and events, and every way a socket is refused or cut off. Nothing else listens or connects anywhere.
import CryptoKit
import Foundation
import Network
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

/// What the phone's socket got.
private enum Got: Equatable {
  case text(String)
  case binary(Data)
  /// The server closed it: its close code, nil when it was cut off without one.
  case closed(UInt16?)
}

/// A WebSocket client on Network.framework, one message at a time.
private final class TestSocket: @unchecked Sendable {
  private let nw: NWConnection
  private let queue = DispatchQueue(label: "app.wavi.test-phone")
  private let got = Mutex<(items: [Got], waiting: CheckedContinuation<Got, Never>?)>(([], nil))

  init(port: UInt16) {
    let parameters = NWParameters.tcp
    parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
    nw = NWConnection(to: .url(URL(string: "ws://127.0.0.1:\(port)/")!), using: parameters)
  }

  /// Connects; false when the server cut it off before it opened.
  func open() async -> Bool {
    let opened: Bool = await withCheckedContinuation { continuation in
      let once = Mutex(false)
      nw.stateUpdateHandler = { [weak self] state in
        let resume = { (value: Bool) -> Bool in
          let first = once.withLock { done in
            defer { done = true }
            return !done
          }
          if first { continuation.resume(returning: value) }
          return first
        }
        switch state {
        case .ready: _ = resume(true)
        // Once open, the pending read reports how it closed (a close frame can come after the socket failed).
        case .failed, .cancelled, .waiting: if resume(false) { self?.deliver(.closed(nil)) }
        default: break
        }
      }
      nw.start(queue: queue)
    }
    if opened { receive() }
    return opened
  }

  private func receive() {
    nw.receiveMessage { [weak self] data, context, _, error in
      guard let self else { return }
      let metadata =
        context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
      if error != nil || metadata == nil, metadata?.opcode != .close {
        self.deliver(.closed(nil))
        return
      }
      switch metadata?.opcode {
      case .text: self.deliver(.text(String(decoding: data ?? Data(), as: UTF8.self)))
      case .binary: self.deliver(.binary(data ?? Data()))
      case .close:
        if case .privateCode(let code) = metadata?.closeCode {
          self.deliver(.closed(code))
        } else {
          self.deliver(.closed(nil))
        }
        self.nw.cancel()
        return
      default: break
      }
      self.receive()
    }
  }

  private func deliver(_ item: Got) {
    let waiting = got.withLock { state -> CheckedContinuation<Got, Never>? in
      if case .closed = item, state.items.contains(where: { if case .closed = $0 { true } else { false } }) {
        return nil
      }
      if let waiting = state.waiting {
        state.waiting = nil
        return waiting
      }
      state.items.append(item)
      return nil
    }
    waiting?.resume(returning: item)
  }

  /// The next message, or how it closed.
  func next() async -> Got {
    await withCheckedContinuation { continuation in
      let ready = got.withLock { state -> Got? in
        if !state.items.isEmpty { return state.items.removeFirst() }
        state.waiting = continuation
        return nil
      }
      if let ready { continuation.resume(returning: ready) }
    }
  }

  /// Skips messages until it closes; its close code.
  func closeCode() async -> UInt16? {
    while true {
      if case .closed(let code) = await next() { return code }
    }
  }

  func send(_ value: OrderedJSON) { sendText(value.stringify()) }

  func sendText(_ text: String) { send(Data(text.utf8), .text) }

  func send(_ data: Data, _ opcode: NWProtocolWebSocket.Opcode = .binary) {
    let context = NWConnection.ContentContext(
      identifier: "m", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
    nw.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
  }

  func close() { nw.cancel() }
}

private func obj(_ fields: [(String, OrderedJSON)]) -> OrderedJSON { .object(JSONObject(fields)) }

private func json(_ got: Got) -> JSONObject? {
  if case .text(let text) = got { return OrderedJSON.parse(text)?.object }
  return nil
}

/// A paired phone's credentials.
private struct Paired {
  let device: String
  let secret: String
  let name: String
}

/// A server on a free port of 127.0.0.1 with an in-memory device list.
private final class Rig: @unchecked Sendable {
  let identity = RemoteCrypto.newIdentity()
  let devices: DeviceStore
  /// Set to make every save of the device list fail.
  final class Switch: Sendable {
    let on = Mutex(false)
  }
  let failSaves = Switch()
  /// What the server reported.
  final class Events: Sendable {
    let changes = Mutex(0)
    let closedConnections = Mutex<[String]>([])
  }
  let events = Events()
  let server: RemoteServer
  var port: UInt16 = 0

  init(
    handle: @escaping @Sendable (RemoteConnection, PhoneRequest) async throws -> RemoteResult = { _, _ in
      .ok(.string("pong"))
    }
  ) {
    let events = self.events
    let failSaves = self.failSaves
    devices = DeviceStore(
      io: DeviceIo(
        load: { nil },
        save: { _ in if failSaves.on.withLock({ $0 }) { throw POSIXError(.ENOSPC) } }))
    let devices = self.devices
    server = RemoteServer(
      RemoteServerOptions(
        identity: identity, devices: devices, name: { "Test Mac" }, urls: { ["ws://127.0.0.1:1"] }, version: "0.0.0",
        handle: handle, onClose: { c in events.closedConnections.withLock { $0.append(c.id) } },
        onChange: { events.changes.withLock { $0 += 1 } }, lang: .en))
  }

  func start() async throws {
    try await server.start(port: 0, host: "127.0.0.1")
    port = try #require(server.port)
  }

  func socket() async throws -> TestSocket {
    let socket = TestSocket(port: port)
    try #require(await socket.open())
    return socket
  }

  /// Pairs as after a scan: the Mac's key from the QR code, the code typed or scanned. Throws the refusal's reason.
  func pair(code: String, name: String = "Jacoy 的 iPhone", macPublic: String? = nil) async throws -> Paired {
    let socket = try await socket()
    defer { socket.close() }
    let phone = Curve25519.KeyAgreement.PrivateKey()
    let key = try #require(RemoteCrypto.pairingKey(phone, phonePublic: macPublic ?? identity.publicKey, code: code))
    let box = RemoteCrypto.seal(key: key, counter: 0, Data(obj([("name", .string(name))]).stringify().utf8))
    socket.send(
      obj([
        ("t", .string("pair")), ("key", .string(RemoteCrypto.b64u(phone.publicKey.rawRepresentation))),
        ("box", .string(RemoteCrypto.b64u(box))),
      ]))
    let answer = try #require(json(await socket.next()))
    if answer["t"]?.string == "error" { throw Refused(reason: answer["error"]?.string ?? "") }
    let sealed = try #require(RemoteCrypto.fromB64u(answer["box"]?.string))
    let opened = try #require(RemoteCrypto.open(key: key, counter: 1, sealed))
    let body = try #require(OrderedJSON.parse(String(decoding: opened, as: UTF8.self))?.object)
    return Paired(device: body["device"]!.string!, secret: body["secret"]!.string!, name: body["name"]!.string!)
  }

  /// The typed-code PAKE on `socket`: the Mac's public key from its box, or the refusal.
  func pake(_ socket: TestSocket, code: String) async throws -> String {
    let x = RemoteCrypto.randomScalar()
    let a = try #require(RemoteCrypto.multiply(x, RemoteCrypto.pakeBase(code)))
    socket.send(obj([("t", .string("pake")), ("a", .string(RemoteCrypto.b64u(a)))]))
    let answer = try #require(json(await socket.next()))
    if answer["t"]?.string == "error" { throw Refused(reason: answer["error"]?.string ?? "") }
    let b = try #require(RemoteCrypto.fromB64u(answer["b"]?.string, count: 32))
    let shared = try #require(RemoteCrypto.multiply(x, b))
    let key = RemoteCrypto.hkdf(shared, salt: a + b, info: "wavi pake v1")
    guard
      let opened = RemoteCrypto.open(key: key, counter: 0, try #require(RemoteCrypto.fromB64u(answer["box"]?.string)))
    else { throw Refused(reason: "box does not open") }
    return try #require(OrderedJSON.parse(String(decoding: opened, as: UTF8.self))?.object?["key"]?.string)
  }

  /// Connects as a paired phone: the hello event and the phone's cipher.
  func connect(_ paired: Paired, secret: String? = nil) async throws -> (TestSocket, FrameCipher, OrderedJSON) {
    let socket = try await socket()
    socket.send(obj([("t", .string("hello")), ("device", .string(paired.device))]))
    let challenge = try #require(json(await socket.next()))
    if challenge["t"]?.string == "error" { throw Refused(reason: challenge["error"]?.string ?? "") }
    let serverNonce = try #require(RemoteCrypto.fromB64u(challenge["nonce"]?.string, count: 16))
    let clientNonce = RemoteCrypto.random(16)
    let secretBytes = try #require(RemoteCrypto.fromB64u(secret ?? paired.secret, count: 32))
    let proof = RemoteCrypto.authProof(secret: secretBytes, serverNonce: serverNonce, clientNonce: clientNonce)
    socket.send(
      obj([
        ("t", .string("auth")), ("nonce", .string(RemoteCrypto.b64u(clientNonce))),
        ("proof", .string(RemoteCrypto.b64u(proof))),
      ]))
    let keys = RemoteCrypto.sessionKeys(secret: secretBytes, serverNonce: serverNonce, clientNonce: clientNonce)
    var cipher = FrameCipher(sendKey: keys.fromPhone, receiveKey: keys.toPhone)
    let first = await socket.next()
    if let refusal = json(first) { throw Refused(reason: refusal["error"]?.string ?? "") }
    guard case .binary(let frame) = first, let hello = cipher.open(frame) else { throw Refused(reason: "\(first)") }
    return (socket, cipher, hello)
  }
}

private struct Refused: Error, Equatable {
  let reason: String
}

private func nextEvent(_ socket: TestSocket, _ cipher: inout FrameCipher) async throws -> OrderedJSON {
  let got = await socket.next()
  guard case .binary(let frame) = got else { throw Refused(reason: "\(got)") }
  let opened = cipher.open(frame)
  return try #require(opened)
}

@Suite(.serialized) struct RemoteServerTests {
  @Test func pairsWithTheCodeOnceAndStoresTheSecret() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let code = try #require(rig.server.pairing()).code
    #expect(code.utf16.count == 6 && code.allSatisfy { Remote.pairingAlphabet.contains($0) })
    let paired = try await rig.pair(code: code)
    #expect(paired.name == "Test Mac")
    #expect(rig.devices.get(paired.device)?.name == "Jacoy 的 iPhone")
    #expect(rig.devices.get(paired.device)?.secret == paired.secret)
    // The code is used up.
    await #expect(throws: Refused(reason: "no pairing code")) { try await rig.pair(code: code) }
  }

  @Test func refusesWrongCodesAndLocksAfterTooMany() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    _ = rig.server.pairing()
    for _ in 0..<Remote.Limits.codeTries {
      await #expect(throws: Refused(reason: "wrong code")) { try await rig.pair(code: "ZZZZZZ") }
    }
    #expect(!rig.server.hasCode())
    // No new code shows up by itself: only 换一个 makes one.
    #expect(rig.server.pairing() == nil)
    #expect(rig.server.pairingLocked)
    let renewed = try #require(rig.server.renewCode())
    #expect(renewed.code.allSatisfy { Remote.pairingAlphabet.contains($0) })
    #expect(!rig.server.pairingLocked)
  }

  @Test func refusesToPairWithoutACode() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    await #expect(throws: Refused(reason: "no pairing code")) { try await rig.pair(code: "ABCDEF") }
    let code = try #require(rig.server.pairing()).code
    rig.server.clearCode()
    await #expect(throws: Refused(reason: "no pairing code")) { try await rig.pair(code: code) }
  }

  @Test func answersTheTypedCodePakeAndCountsEveryAttempt() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let code = try #require(rig.server.pairing()).code
    // A wrong code: the box does not open, and it cost a try.
    let wrong = try await rig.socket()
    await #expect(throws: Refused(reason: "box does not open")) { try await rig.pake(wrong, code: "ZZZZZZ") }
    wrong.close()
    // The right one: the Mac's key, and pairing as after a scan.
    let socket = try await rig.socket()
    #expect(try await rig.pake(socket, code: code) == rig.identity.publicKey)
    socket.close()
    let paired = try await rig.pair(code: code)
    #expect(rig.devices.get(paired.device) != nil)
    // A bad `a` is refused.
    _ = rig.server.renewCode()
    let bad = try await rig.socket()
    bad.send(obj([("t", .string("pake")), ("a", .string(RemoteCrypto.b64u(Data(count: 32))))]))
    #expect(json(await bad.next())?["error"]?.string == "bad message")
    #expect(await bad.closeCode() == 4002)
  }

  @Test func theLastPakeTryMayStillPairButNothingElse() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let code = try #require(rig.server.pairing()).code
    for _ in 0..<(Remote.Limits.codeTries - 1) {
      let socket = try await rig.socket()
      _ = try? await rig.pake(socket, code: "ZZZZZZ")
      socket.close()
    }
    // The last try: this socket may still pair with it; another may not.
    let last = try await rig.socket()
    #expect(try await rig.pake(last, code: code) == rig.identity.publicKey)
    await #expect(throws: Refused(reason: "no pairing code")) { try await rig.pair(code: code) }
    let phone = Curve25519.KeyAgreement.PrivateKey()
    let key = try #require(RemoteCrypto.pairingKey(phone, phonePublic: rig.identity.publicKey, code: code))
    let box = RemoteCrypto.seal(key: key, counter: 0, Data(#"{"name":"last"}"#.utf8))
    last.send(
      obj([
        ("t", .string("pair")), ("key", .string(RemoteCrypto.b64u(phone.publicKey.rawRepresentation))),
        ("box", .string(RemoteCrypto.b64u(box))),
      ]))
    #expect(json(await last.next())?["t"]?.string == "paired")
    #expect(rig.devices.list().map(\.name) == ["last"])
    #expect(!rig.server.hasCode())
    last.close()
  }

  @Test func cutsOffASocketThatSendsMoreThanAHandshake() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let socket = try await rig.socket()
    socket.send(Data(count: 200 * 1024))
    #expect(await socket.closeCode() == nil)
  }

  @Test func letsOnlyAFewUnauthenticatedSocketsInPerAddress() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    var open: [TestSocket] = []
    for _ in 0..<4 { open.append(try await rig.socket()) }
    // The fifth is cut off at once.
    let fifth = TestSocket(port: rig.port)
    let opened = await fifth.open()
    if opened { #expect(await fifth.closeCode() == nil) }
    for socket in open { socket.close() }
  }

  @Test func sendsRequestsAnswersAndBroadcastsAndCountsAsOnline() async throws {
    let seen = Mutex<[Int]>([])
    let rig = Rig { connection, request in
      seen.withLock { $0.append(request.id) }
      if case .watch = request.command { throw CancellationError() }
      return .ok(.string(connection.deviceId))
    }
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let paired = try await rig.pair(code: try #require(rig.server.pairing()).code)
    var (socket, cipher, hello) = try await rig.connect(paired)
    #expect(
      hello.stringify()
        == #"{"event":"hello","data":{"name":"Test Mac","version":"0.0.0","protocol":1,"urls":["ws://127.0.0.1:1"]}}"#)
    #expect(rig.server.online() == [paired.device])
    #expect(rig.devices.get(paired.device)?.lastSeenAt != nil)
    socket.send(cipher.seal(obj([("id", .number(7)), ("type", .string("snapshot"))])))
    #expect(try await nextEvent(socket, &cipher).stringify() == #"{"re":7,"ok":true,"data":"\#(paired.device)"}"#)
    // A handler that throws answers with a failure.
    socket.send(cipher.seal(obj([("id", .number(8)), ("type", .string("watch")), ("session", .null)])))
    #expect(
      try await nextEvent(socket, &cipher).stringify()
        == #"{"re":8,"ok":false,"error":"Something went wrong handling the request"}"#)
    // An invalid request is answered without the handler.
    socket.send(cipher.seal(obj([("id", .number(9)), ("type", .string("rm-rf"))])))
    #expect(try await nextEvent(socket, &cipher).stringify() == #"{"re":9,"ok":false,"error":"Invalid request"}"#)
    socket.send(cipher.seal(obj([("id", .string("x")), ("type", .string("rm-rf"))])))
    #expect(try await nextEvent(socket, &cipher).stringify() == #"{"re":-1,"ok":false,"error":"Invalid request"}"#)
    #expect(seen.withLock { $0 } == [7, 8])
    rig.server.broadcast(obj([("event", .string("prompts")), ("data", .array([]))]))
    #expect(try await nextEvent(socket, &cipher).stringify() == #"{"event":"prompts","data":[]}"#)
    socket.close()
    for _ in 0..<200 where !rig.server.online().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(rig.server.online().isEmpty)
    #expect(rig.events.closedConnections.withLock { $0.count } == 1)
  }

  @Test func closesOnAReplayedFrameAndOnPlaintextAfterTheHandshake() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let paired = try await rig.pair(code: try #require(rig.server.pairing()).code)
    var (socket, cipher, _) = try await rig.connect(paired)
    let frame = cipher.seal(obj([("id", .number(1)), ("type", .string("snapshot"))]))
    socket.send(frame)
    _ = try await nextEvent(socket, &cipher)
    socket.send(frame)
    #expect(await socket.closeCode() == 4002)
    let (plain, _, _) = try await rig.connect(paired)
    plain.sendText(#"{"id":1,"type":"snapshot"}"#)
    #expect(await plain.closeCode() == 4002)
  }

  @Test func refusesAnUnknownDeviceAndAWrongSecret() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let paired = try await rig.pair(code: try #require(rig.server.pairing()).code)
    await #expect(throws: Refused(reason: "unknown device")) {
      _ = try await rig.connect(Paired(device: "nobody-here", secret: paired.secret, name: ""))
    }
    await #expect(throws: Refused(reason: "bad proof")) {
      _ = try await rig.connect(paired, secret: RemoteCrypto.b64u(RemoteCrypto.random(32)))
    }
  }

  @Test func disconnectsARevokedPhoneAndLetsItInNoMore() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let paired = try await rig.pair(code: try #require(rig.server.pairing()).code)
    let (socket, _, _) = try await rig.connect(paired)
    #expect(try rig.server.revoke(paired.device))
    #expect(await socket.closeCode() == 4003)
    #expect(try !rig.server.revoke(paired.device))
    await #expect(throws: Refused(reason: "unknown device")) { _ = try await rig.connect(paired) }
  }

  @Test func aRevokeThatCannotBeSavedThrowsAndLeavesThePhonePairedAndConnected() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let paired = try await rig.pair(code: try #require(rig.server.pairing()).code)
    let (socket, _, _) = try await rig.connect(paired)
    let changes = rig.events.changes.withLock { $0 }
    rig.failSaves.on.withLock { $0 = true }
    #expect(throws: POSIXError(.ENOSPC)) { try rig.server.revoke(paired.device) }
    #expect(rig.devices.get(paired.device) != nil)
    #expect(rig.server.online() == [paired.device])
    #expect(rig.events.changes.withLock { $0 } == changes)
    rig.failSaves.on.withLock { $0 = false }
    #expect(try rig.server.revoke(paired.device))
    #expect(await socket.closeCode() == 4003)
  }

  @Test func aPairingThatCannotBeSavedAddsNobody() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    rig.failSaves.on.withLock { $0 = true }
    await #expect(throws: Refused(reason: "bad message")) {
      _ = try await rig.pair(code: try #require(rig.server.pairing()).code)
    }
    #expect(rig.devices.list().isEmpty)
  }

  @Test func aListenerOutlivesANetworkWaitAndCanStartAgainAfterItFailed() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let listener = try #require(rig.server.currentListener)
    // A network change after it was ready: waited out, still listening.
    rig.server.listenerChanged(listener, .waiting(.posix(.ENETDOWN)))
    #expect(rig.server.listening)
    _ = try await rig.socket()
    // Failed: forgotten (the app is told), so start listens again.
    let changes = rig.events.changes.withLock { $0 }
    rig.server.listenerChanged(listener, .failed(.posix(.ENETDOWN)))
    #expect(!rig.server.listening)
    #expect(rig.events.changes.withLock { $0 } == changes + 1)
    try await rig.start()
    #expect(rig.server.listening)
    #expect(rig.server.currentListener !== listener)
    _ = try await rig.socket()
  }

  @Test func dropsASocketWhoseFirstMessageIsBad() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    for message in ["not json", "[1]", #"{"t":"auth"}"#, String(repeating: " ", count: 8 * 1024 + 1) + "{}"] {
      let socket = try await rig.socket()
      socket.sendText(message)
      let error = json(await socket.next())?["error"]?.string
      #expect(error == (message.hasPrefix("{\"t\"") ? "unexpected message" : "bad message"), "\(message.prefix(20))")
      #expect(await socket.closeCode() == 4002)
    }
    let binary = try await rig.socket()
    binary.send(Data("{}".utf8))
    #expect(json(await binary.next())?["error"]?.string == "bad message")
  }

  @Test func refusesAPortInUse() async throws {
    let rig = Rig()
    try await rig.start()
    defer { Task { await rig.server.stop() } }
    let other = Rig()
    await #expect(throws: RemoteServerError.self) { try await other.server.start(port: rig.port, host: "127.0.0.1") }
  }
}
