// The phone server (PRD F22): a WebSocket listener for paired phones. Before a phone is authenticated it may only pair
// (with the current one-time code, scanned or typed through the PAKE) or answer a challenge with its device secret
// (RemoteCrypto has the handshake); after that every frame is encrypted and counted, and carries one request or one
// answer / event. The port of src/main/remote/server.ts on Network.framework (NWListener with NWProtocolWebSocket); the
// caller supplies what the requests do.
import Foundation
import Network
import WaviKit

public struct RemoteConnection: Sendable {
  /// One per socket.
  public let id: String
  public let deviceId: String
  /// Sends an event or an answer, encrypted; dropped once the socket is closing.
  public let send: @Sendable (OrderedJSON) -> Void
}

public struct PairingCode: Hashable, Sendable {
  public var code: String
  public var expiresAt: Double
}

public struct RemoteServerOptions: Sendable {
  public var identity: RemoteCrypto.Identity
  public var devices: DeviceStore
  /// The Mac's name the phone shows.
  public var name: @Sendable () -> String
  /// Where the phone can reach this Mac now: `hello` brings it, so a phone keeps up with a changed LAN address.
  public var urls: (@Sendable () -> [String])?
  public var version: String
  /// What a request does; a throw answers it with a failure.
  public var handle: @Sendable (RemoteConnection, PhoneRequest) async throws -> RemoteResult
  public var onOpen: (@Sendable (RemoteConnection) -> Void)?
  public var onClose: (@Sendable (RemoteConnection) -> Void)?
  /// Devices, who is online or the pairing code changed (设置 · 手机 redraws).
  public var onChange: (@Sendable () -> Void)?
  public var now: @Sendable () -> Double
  /// The language of the failures the phone is told.
  public var lang: Lang

  public init(
    identity: RemoteCrypto.Identity, devices: DeviceStore, name: @escaping @Sendable () -> String,
    urls: (@Sendable () -> [String])? = nil, version: String,
    handle: @escaping @Sendable (RemoteConnection, PhoneRequest) async throws -> RemoteResult,
    onOpen: (@Sendable (RemoteConnection) -> Void)? = nil, onClose: (@Sendable (RemoteConnection) -> Void)? = nil,
    onChange: (@Sendable () -> Void)? = nil, now: @escaping @Sendable () -> Double = WallClock.milliseconds, lang: Lang
  ) {
    self.identity = identity
    self.devices = devices
    self.name = name
    self.urls = urls
    self.version = version
    self.handle = handle
    self.onOpen = onOpen
    self.onClose = onClose
    self.onChange = onChange
    self.now = now
    self.lang = lang
  }
}

public enum RemoteServerError: Error {
  case cannotListen(String)
}

public final class RemoteServer: @unchecked Sendable {
  /// A socket must pair or authenticate within this.
  static let handshake: DispatchTimeInterval = .seconds(15)
  /// Plaintext handshake messages are small (UTF-16 units of the decoded text, as the TS measures them).
  static let handshakeChars = 8 * 1024
  /// What a socket may send before it is authenticated, counted as it arrives (WebSocket payload bytes; the TS counts
  /// the TCP bytes, frame headers included), so a big message is cut off before it is all buffered.
  static let handshakeWireBytes = 64 * 1024
  static let maxUnauthenticated = 16
  static let maxUnauthenticatedPerAddress = 4
  static let pingEvery: DispatchTimeInterval = .seconds(25)
  /// A socket asked to close that does not answer is cut off after this.
  static let closeGrace: DispatchTimeInterval = .seconds(1)

  private enum Stage {
    case new
    case challenged(deviceId: String, nonce: Data)
    case open(cipher: FrameCipher, connection: RemoteConnection)
  }

  /// One socket; its fields are read and written under `lock`.
  private final class Peer: @unchecked Sendable {
    let nw: NWConnection
    let address: String
    var stage = Stage.new
    /// Set once the socket is being closed: what still arrives is dropped.
    var ended = false
    var counted = true
    var wire = 0
    var alive = true
    var closed = false
    var handshakeTimer: DispatchWorkItem?
    /// The message being received, in parts.
    var message = Data()

    init(nw: NWConnection, address: String) {
      self.nw = nw
      self.address = address
    }
  }

  private let options: RemoteServerOptions
  /// Everything below; recursive, as the callbacks run while it is held and may call back in.
  private let lock = NSRecursiveLock()
  private let queue = DispatchQueue(label: "app.wavi.remote-server")
  private var listener: NWListener?
  private var pinger: DispatchSourceTimer?
  private var code: (PairingCode, tries: Int)?
  /// Too many wrong codes: no new one until the user asks for it (换一个).
  private var locked = false
  /// The socket whose PAKE used the code's last try: it may still pair with it (its code may have been right); the
  /// code goes once it has, or tried something else, or closed. Nobody else may use the code meanwhile.
  private var lastTryBy: ObjectIdentifier?
  private var peers: [ObjectIdentifier: Peer] = [:]
  /// The open connections, in the order they opened (a JavaScript Map's).
  private var sockets: [(connection: RemoteConnection, peer: Peer)] = []
  private var unauthenticated = 0
  private var pendingByAddress: [String: Int] = [:]

  public init(_ options: RemoteServerOptions) { self.options = options }

  private func locking<R>(_ body: () throws -> R) rethrows -> R {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }

  public var listening: Bool { locking { listener != nil } }

  /// The port it listens on (the one asked for, or the free one picked for port 0).
  public var port: UInt16? { locking { listener?.port?.rawValue } }

  /// Listens on `host:port`; returns once it does, throws when it cannot.
  public func start(port: UInt16, host: String = "0.0.0.0") async throws {
    if listening { return }
    let ws = NWProtocolWebSocket.Options()
    ws.autoReplyPing = true
    ws.maximumMessageSize = Remote.Limits.frameBytes
    let parameters = NWParameters.tcp
    parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
    parameters.requiredLocalEndpoint = .hostPort(
      host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
    let listener: NWListener
    do {
      listener = try NWListener(using: parameters)
    } catch {
      throw RemoteServerError.cannotListen("\(error)")
    }
    listener.newConnectionHandler = { [weak self] nw in self?.accept(nw) }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      let resumed = Shared(false)
      listener.stateUpdateHandler = { [weak self] state in
        let first = resumed.with { done -> Bool in
          defer { done = true }
          return !done
        }
        guard first else {
          self?.listenerChanged(listener, state)
          return
        }
        switch state {
        case .ready:
          // Kept before `start` returns, on the listener's queue, so a `.failed` right after finds it.
          self?.adopt(listener)
          continuation.resume()
        case .failed(let error), .waiting(let error):
          listener.cancel()
          continuation.resume(throwing: RemoteServerError.cannotListen("\(error)"))
        default: resumed.with { $0 = false }
        }
      }
      listener.start(queue: queue)
    }
  }

  /// A listener that is ready: the server's, with a pinger.
  private func adopt(_ listener: NWListener) {
    locking {
      self.listener = listener
      let pinger = DispatchSource.makeTimerSource(queue: queue)
      pinger.schedule(deadline: .now() + Self.pingEvery, repeating: Self.pingEvery)
      pinger.setEventHandler { [weak self] in self?.ping() }
      pinger.resume()
      self.pinger = pinger
    }
  }

  /// A state of a listener after it was ready. `.waiting` (no usable network for now) is waited out: the listener
  /// comes back by itself, as the TS's ws server stays up through a network change. `.failed` ends it: the server
  /// forgets it and its pinger and tells the app, so `start` can listen again (the open sockets keep going).
  func listenerChanged(_ listener: NWListener, _ state: NWListener.State) {
    guard case .failed = state else { return }
    let ended = locking { () -> Bool in
      guard self.listener === listener else { return false }
      self.listener = nil
      pinger?.cancel()
      pinger = nil
      return true
    }
    listener.cancel()
    if ended { options.onChange?() }
  }

  /// The listener, for the tests.
  var currentListener: NWListener? { locking { listener } }

  public func stop() async {
    let (listener, all) = locking { () -> (NWListener?, [Peer]) in
      let listener = self.listener
      self.listener = nil
      pinger?.cancel()
      pinger = nil
      let all = Array(peers.values)
      return (listener, all)
    }
    guard let listener else { return }
    for peer in all { peer.nw.forceCancel() }
    listener.cancel()
    locking {
      sockets = []
      peers = [:]
    }
    options.onChange?()
  }

  /// The code 设置 · 手机 shows; a new one when there is none or it expired; nil after too many wrong codes.
  public func pairing() -> PairingCode? {
    locking {
      if locked { return nil }
      let now = options.now()
      if code == nil || code!.0.expiresAt <= now {
        code = (PairingCode(code: Self.newCode(), expiresAt: now + Double(Remote.Limits.codeMs)), 0)
      }
      return code!.0
    }
  }

  /// 换一个: also after too many wrong codes.
  public func renewCode() -> PairingCode? {
    let code = locking { () -> PairingCode? in
      self.code = nil
      locked = false
      lastTryBy = nil
      return pairing()
    }
    options.onChange?()
    return code
  }

  /// 设置 · 手机 closed: nothing can pair until it is opened again.
  public func clearCode() {
    locking {
      code = nil
      lastTryBy = nil
    }
  }

  public func hasCode() -> Bool { locking { code.map { $0.0.expiresAt > options.now() } ?? false } }

  /// Too many wrong codes were tried; 换一个 makes a new one.
  public var pairingLocked: Bool { locking { locked } }

  public func online() -> Set<String> { locking { Set(sockets.map(\.connection.deviceId)) } }

  public func connections() -> [RemoteConnection] { locking { sockets.map(\.connection) } }

  public func broadcast(_ event: OrderedJSON) {
    for connection in connections() { connection.send(event) }
  }

  /// Forgets a phone and closes its sockets at once: nothing it sends after this is acted on. A failed save is thrown
  /// before anything is closed (the phone is still paired, on disk and in memory), as the TS's `remove` throws.
  @discardableResult
  public func revoke(_ deviceId: String) throws -> Bool {
    let removed = try options.devices.remove(deviceId)
    locking { disconnect(deviceId) }
    if removed { options.onChange?() }
    return removed
  }

  // MARK: - Sockets

  static func newCode() -> String {
    let alphabet = Array(Remote.pairingAlphabet)
    return String(RemoteCrypto.random(Remote.pairingCodeLength).map { alphabet[Int($0) % alphabet.count] })
  }

  private func disconnect(_ deviceId: String) {
    for (connection, peer) in sockets where connection.deviceId == deviceId { end(peer, 4003, "revoked") }
  }

  private func ping() {
    locking {
      for peer in peers.values {
        if !peer.alive {
          peer.nw.forceCancel()
          continue
        }
        peer.alive = false
        let metadata = NWProtocolWebSocket.Metadata(opcode: .ping)
        metadata.setPongHandler(queue) { [weak self, weak peer] error in
          guard error == nil, let self, let peer else { return }
          self.locking { peer.alive = true }
        }
        let context = NWConnection.ContentContext(identifier: "ping", metadata: [metadata])
        peer.nw.send(content: nil, contentContext: context, isComplete: true, completion: .idempotent)
      }
    }
  }

  private static func address(of nw: NWConnection) -> String {
    if case .hostPort(let host, _) = nw.endpoint { return "\(host)" }
    return ""
  }

  private func accept(_ nw: NWConnection) {
    locking {
      let address = Self.address(of: nw)
      let pending = pendingByAddress[address] ?? 0
      if unauthenticated >= Self.maxUnauthenticated || pending >= Self.maxUnauthenticatedPerAddress {
        nw.forceCancel()
        return
      }
      unauthenticated += 1
      pendingByAddress[address] = pending + 1
      let peer = Peer(nw: nw, address: address)
      peers[ObjectIdentifier(peer)] = peer
      let timer = DispatchWorkItem { [weak self, weak peer] in
        guard let self, let peer else { return }
        self.locking {
          peer.ended = true
          peer.nw.forceCancel()
        }
      }
      peer.handshakeTimer = timer
      queue.asyncAfter(deadline: .now() + Self.handshake, execute: timer)
      nw.stateUpdateHandler = { [weak self, weak peer] state in
        guard let self, let peer else { return }
        switch state {
        case .failed, .cancelled: self.closed(peer)
        default: break
        }
      }
      nw.start(queue: queue)
      receive(peer)
    }
  }

  private func uncount(_ peer: Peer) {
    guard peer.counted else { return }
    peer.counted = false
    unauthenticated -= 1
    let left = (pendingByAddress[peer.address] ?? 1) - 1
    pendingByAddress[peer.address] = left > 0 ? left : nil
  }

  /// The socket is gone (`close` in the TS).
  private func closed(_ peer: Peer) {
    let (connection, notify) = locking { () -> (RemoteConnection?, Bool) in
      guard !peer.closed else { return (nil, false) }
      peer.closed = true
      peer.ended = true
      peer.handshakeTimer?.cancel()
      uncount(peer)
      peers[ObjectIdentifier(peer)] = nil
      var notify = false
      if lastTryBy == ObjectIdentifier(peer) {
        lock(notify: false)
        notify = true
      }
      guard case .open(_, let connection) = peer.stage else { return (nil, notify) }
      sockets.removeAll { $0.peer === peer }
      return (connection, true)
    }
    if let connection { options.onClose?(connection) }
    if notify { options.onChange?() }
  }

  /// Asks the socket to close with `code`; cut off if it does not within the grace.
  private func end(_ peer: Peer, _ code: UInt16, _ reason: String) {
    if peer.ended { return }
    peer.ended = true
    let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
    metadata.closeCode = .privateCode(code)
    let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
    peer.nw.send(content: Data(reason.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    queue.asyncAfter(deadline: .now() + Self.closeGrace) { [weak peer] in peer?.nw.forceCancel() }
  }

  private func sendText(_ peer: Peer, _ value: OrderedJSON) {
    let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
    let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
    peer.nw.send(
      content: Data(value.stringify().utf8), contentContext: context, isComplete: true, completion: .idempotent)
  }

  private func refuse(_ peer: Peer, _ code: UInt16, _ reason: String) {
    if peer.ended { return }
    sendText(peer, .object(JSONObject([("t", .string("error")), ("error", .string(reason))])))
    end(peer, code, reason)
  }

  /// Reads the next part of a message: before authentication in small parts, each counted, so a socket that sends more
  /// than a handshake is cut off before its message is all buffered.
  private func receive(_ peer: Peer) {
    let most = peer.counted ? Self.handshakeWireBytes + 1 : Remote.Limits.frameBytes
    peer.nw.receive(minimumIncompleteLength: 1, maximumLength: most) {
      [weak self, weak peer] data, context, complete, error in
      guard let self, let peer else { return }
      let more = self.locking { () -> Bool in
        if let data, !data.isEmpty {
          if peer.counted {
            peer.wire += data.count
            if peer.wire > Self.handshakeWireBytes {
              peer.nw.forceCancel()
              return false
            }
          }
          peer.message.append(data)
        }
        guard error == nil else { return false }
        let metadata =
          context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
        if complete {
          let message = peer.message
          peer.message = Data()
          switch metadata?.opcode {
          case .close:
            peer.nw.cancel()
            return false
          case .text: self.message(peer, message, binary: false)
          case .binary: self.message(peer, message, binary: true)
          default: break
          }
        }
        // The peer closed its side.
        return !(complete && context?.isFinal == true && data == nil)
      }
      // A read that ends the socket (an error, the peer's close or end of stream) ends the connection too, so its slot
      // and its device's online state go at once.
      if more { self.receive(peer) } else { peer.nw.cancel() }
    }
  }

  private func message(_ peer: Peer, _ data: Data, binary: Bool) {
    if peer.ended { return }
    if case .open(var cipher, let connection) = peer.stage {
      // Revoked, or pushed out by newer phones: it may not act any more.
      guard options.devices.get(connection.deviceId) != nil else { return end(peer, 4003, "revoked") }
      let opened = binary ? cipher.open(data) : nil
      peer.stage = .open(cipher: cipher, connection: connection)
      guard let request = opened, request != .null else { return end(peer, 4002, "bad frame") }
      guard let parsed = Remote.parsePhoneRequest(request) else {
        let id: OrderedJSON = request.object?["id"]?.number.map(OrderedJSON.number) ?? .number(-1)
        connection.send(
          .object(
            JSONObject([("re", id), ("ok", .bool(false)), ("error", .string(Remote.invalidRequest(options.lang)))])))
        return
      }
      let handle = options.handle
      let failed = Remote.requestFailed(options.lang)
      Task {
        let result: RemoteResult
        do {
          result = try await handle(connection, parsed)
        } catch {
          result = .failed(failed)
        }
        connection.send(result.response(to: parsed.id))
      }
      return
    }
    guard !binary, let text = Optional(String(decoding: data, as: UTF8.self)), text.utf16.count <= Self.handshakeChars,
      let message = OrderedJSON.parse(text)?.object
    else { return refuse(peer, 4002, "bad message") }

    let kind = message["t"]?.string
    if lastTryBy == ObjectIdentifier(peer) && kind != "pair" { lock(notify: true) }
    if case .new = peer.stage, kind == "pake" { return pake(peer, message) }
    if case .new = peer.stage, kind == "pair" { return pair(peer, message) }
    if case .new = peer.stage, kind == "hello" {
      guard let device = options.devices.get(message["device"]?.string) else {
        return refuse(peer, 4001, "unknown device")
      }
      let nonce = RemoteCrypto.random(16)
      peer.stage = .challenged(deviceId: device.id, nonce: nonce)
      return sendText(
        peer, .object(JSONObject([("t", .string("challenge")), ("nonce", .string(RemoteCrypto.b64u(nonce)))])))
    }
    if case .challenged(let deviceId, let nonce) = peer.stage, kind == "auth" {
      guard let device = options.devices.get(deviceId),
        let clientNonce = RemoteCrypto.fromB64u(message["nonce"]?.string, count: 16)
      else { return refuse(peer, 4001, "unknown device") }
      let secret = RemoteCrypto.fromB64u(device.secret, count: 32)!
      let proof = RemoteCrypto.authProof(secret: secret, serverNonce: nonce, clientNonce: clientNonce)
      guard RemoteCrypto.proofMatches(proof, RemoteCrypto.fromB64u(message["proof"]?.string, count: 32)) else {
        return refuse(peer, 4001, "bad proof")
      }
      let keys = RemoteCrypto.sessionKeys(secret: secret, serverNonce: nonce, clientNonce: clientNonce)
      let connection = RemoteConnection(
        id: RemoteCrypto.b64u(RemoteCrypto.random(9)), deviceId: device.id,
        send: { [weak self, weak peer] value in
          guard let self, let peer else { return }
          self.locking {
            guard !peer.ended, case .open(var cipher, let connection) = peer.stage else { return }
            let frame = cipher.seal(value)
            peer.stage = .open(cipher: cipher, connection: connection)
            let metadata = NWProtocolWebSocket.Metadata(opcode: .binary)
            let context = NWConnection.ContentContext(identifier: "frame", metadata: [metadata])
            peer.nw.send(content: frame, contentContext: context, isComplete: true, completion: .idempotent)
          }
        })
      peer.handshakeTimer?.cancel()
      uncount(peer)
      peer.stage = .open(cipher: FrameCipher(sendKey: keys.toPhone, receiveKey: keys.fromPhone), connection: connection)
      sockets.append((connection, peer))
      try? options.devices.touch(device.id)
      var hello: [(String, OrderedJSON)] = [
        ("name", .string(options.name())), ("version", .string(options.version)),
        ("protocol", .number(Double(Remote.protocolVersion))),
      ]
      if let urls = options.urls { hello.append(("urls", .array(urls().map(OrderedJSON.string)))) }
      connection.send(.object(JSONObject([("event", .string("hello")), ("data", .object(JSONObject(hello)))])))
      options.onOpen?(connection)
      options.onChange?()
      return
    }
    refuse(peer, 4002, "unexpected message")
  }

  private func lock(notify: Bool) {
    code = nil
    locked = true
    lastTryBy = nil
    if notify { options.onChange?() }
  }

  /// One more try of the current code; the code goes after too many.
  private func spendTry() {
    guard code != nil else { return }
    code!.tries += 1
    if code!.tries >= Remote.Limits.codeTries { lock(notify: true) }
  }

  /// The code, unless it expired or its tries are used up (except, for its last try's socket, to pair).
  private func usableCode(_ peer: Peer) -> (PairingCode, tries: Int)? {
    guard let current = code, current.0.expiresAt > options.now() else { return nil }
    return current.tries < Remote.Limits.codeTries || lastTryBy == ObjectIdentifier(peer) ? current : nil
  }

  /// A typed code: every attempt tests one code, so it costs a try whether or not it was right.
  private func pake(_ peer: Peer, _ message: JSONObject) {
    guard let current = usableCode(peer), current.tries < Remote.Limits.codeTries else {
      return refuse(peer, 4004, "no pairing code")
    }
    let reply = RemoteCrypto.pakeReply(
      code: current.0.code, a: message["a"]?.string, macPublic: options.identity.publicKey)
    code!.tries += 1
    if code!.tries >= Remote.Limits.codeTries {
      guard reply != nil else {
        lock(notify: true)
        return refuse(peer, 4002, "bad message")
      }
      // The last try: this socket may still pair; the code goes after that (or when it does anything else).
      lastTryBy = ObjectIdentifier(peer)
      options.onChange?()
    }
    guard let reply else { return refuse(peer, 4002, "bad message") }
    sendText(peer, .object(JSONObject([("t", .string("pake")), ("b", .string(reply.b)), ("box", .string(reply.box))])))
  }

  private func pair(_ peer: Peer, _ message: JSONObject) {
    guard let current = usableCode(peer) else { return refuse(peer, 4004, "no pairing code") }
    let key = message["key"]?.string.flatMap {
      RemoteCrypto.pairingKey(options.identity.privateKey, phonePublic: $0, code: current.0.code)
    }
    let box = RemoteCrypto.fromB64u(message["box"]?.string)
    let opened = key.flatMap { key in box.flatMap { RemoteCrypto.open(key: key, counter: 0, $0) } }
    let name = opened.flatMap { OrderedJSON.parse(String(decoding: $0, as: UTF8.self))?.object?["name"]?.string }
    guard let key, let name else {
      spendTry()
      return refuse(peer, 4005, "wrong code")
    }
    guard let (device, evicted) = try? options.devices.add(name: name) else {
      return refuse(peer, 4002, "bad message")
    }
    for id in evicted { disconnect(id) }
    // One phone per code.
    code = nil
    lastTryBy = nil
    let body = OrderedJSON.object(
      JSONObject([
        ("device", .string(device.id)), ("secret", .string(device.secret)), ("name", .string(options.name())),
      ]))
    let sealed = RemoteCrypto.seal(key: key, counter: 1, Data(body.stringify().utf8))
    sendText(peer, .object(JSONObject([("t", .string("paired")), ("box", .string(RemoteCrypto.b64u(sealed)))])))
    options.onChange?()
  }
}
