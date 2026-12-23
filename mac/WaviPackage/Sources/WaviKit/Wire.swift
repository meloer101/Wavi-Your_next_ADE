// The pty daemon's socket protocol, ported from src/pty-daemon/wire.ts: newline-delimited JSON over a Unix socket under
// <userData>/daemon/. `hello` / `welcome` / `shutdown` are frozen across protocol versions, so a newer app can always
// retire an older daemon. The request and event types are in Protocol.swift.
import CryptoKit
import Foundation

public enum Wire {
  /// Bump on any incompatible change to the messages here or in Protocol.swift (PROTOCOL_VERSION).
  public static let protocolVersion = 1
  public static let tokenFile = "token"
  public static let recordFile = "daemon.json"
  /// A frame larger than this ends the connection (a screen snapshot is capped far below it).
  public static let maxFrameBytes = 64 * 1024 * 1024

  /// The executable's hash, as the TS daemon hashes its script: the first 12 hex digits of its SHA1, read in chunks
  /// (the universal binary is ~10 MB, which a whole read would keep in the footprint until the first turn of the run
  /// loop). Both the daemon (in its welcome) and the app (for its bundled daemon, to decide on a live upgrade) compute
  /// it with this function.
  public static func buildId(of path: String?) -> String {
    guard let path, let file = FileHandle(forReadingAtPath: path) else { return "unknown" }
    defer { try? file.close() }
    var hash = Insecure.SHA1()
    do {
      // `read` gives nil or empty data at the end.
      while try autoreleasepool(invoking: {
        guard let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty else { return false }
        hash.update(data: chunk)
        return true
      }) {}
    } catch {
      return "unknown"
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined().prefix(12).description
  }

  /// One message as a frame: compact JSON and a newline (`frame` in wire.ts).
  public static func frame<Message: Encodable>(_ message: Message) throws -> Data {
    var data = try encoder.encode(message)
    data.append(0x0A)
    return data
  }

  private static let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    return encoder
  }()
}

/// The daemon's hook socket (resources/hooks/tr-hook.sh posts there). It outlives the app, so agents keep reporting
/// across restarts; the app learns it from `welcome`.
public struct HookEndpointInfo: Codable, Equatable, Sendable {
  public var socketPath: String
  public var token: String
  /// How long the daemon waits on a relayed PermissionRequest before answering it empty (PRD F22).
  public var permissionRelayMs: Int?

  public init(socketPath: String, token: String, permissionRelayMs: Int? = nil) {
    self.socketPath = socketPath
    self.token = token
    self.permissionRelayMs = permissionRelayMs
  }
}

/// What the daemon writes to `daemon.json` once it listens.
public struct DaemonRecord: Codable, Equatable, Sendable {
  public var pid: Int
  public init(pid: Int) { self.pid = pid }
}

/// The daemon's answer to `hello`.
public struct DaemonWelcome: Codable, Equatable, Sendable {
  public var `protocol`: Int
  public var pid: Int
  public var buildId: String
  public var sessions: [HostSessionInfo]
  /// Null when the daemon serves no hook socket. Always written (the TS type is `HookEndpointInfo | null`).
  public var hooks: HookEndpointInfo?
  /// The daemon hosts pipe sessions (`pipe-*` requests, PRD F23). Left out means no.
  public var pipes: Bool?
  /// What the daemon execs for every new terminal (node-pty's spawn-helper). Null: nothing that can go missing. Left out
  /// by daemons built before it was reported.
  public var spawnHelper: String??
  /// Which daemon answers: `swift` for WaviDaemon; left out by the Node daemon. The app never adopts the other kind.
  public var kind: String?
  /// What the daemon can do besides serving its protocol (`upgrade`: it can replace itself in place on the app's
  /// `upgrade` request). Absent in older daemons, which decode as none.
  public var features: [String]

  public init(
    protocol version: Int, pid: Int, buildId: String, sessions: [HostSessionInfo], hooks: HookEndpointInfo?,
    pipes: Bool? = nil, spawnHelper: String?? = nil, kind: String? = nil, features: [String] = []
  ) {
    self.protocol = version
    self.pid = pid
    self.buildId = buildId
    self.sessions = sessions
    self.hooks = hooks
    self.pipes = pipes
    self.spawnHelper = spawnHelper
    self.kind = kind
    self.features = features
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WireKey.self)
    self.protocol = try c.decode(Int.self, forKey: "protocol")
    pid = try c.decode(Int.self, forKey: "pid")
    buildId = try c.decode(String.self, forKey: "buildId")
    sessions = try c.decode([HostSessionInfo].self, forKey: "sessions")
    hooks = try c.decodeIfPresent(HookEndpointInfo.self, forKey: "hooks")
    pipes = try c.decodeIfPresent(Bool.self, forKey: "pipes")
    spawnHelper = c.contains("spawnHelper") ? .some(try c.decodeIfPresent(String.self, forKey: "spawnHelper")) : .none
    kind = try c.decodeIfPresent(String.self, forKey: "kind")
    features = try c.decodeIfPresent([String].self, forKey: "features") ?? []
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WireKey.self)
    try c.encode(self.protocol, forKey: "protocol")
    try c.encode(pid, forKey: "pid")
    try c.encode(buildId, forKey: "buildId")
    try c.encode(sessions, forKey: "sessions")
    if let hooks { try c.encode(hooks, forKey: "hooks") } else { try c.encodeNil(forKey: "hooks") }
    try c.encodeIfPresent(pipes, forKey: "pipes")
    if case .some(let helper) = spawnHelper {
      if let helper { try c.encode(helper, forKey: "spawnHelper") } else { try c.encodeNil(forKey: "spawnHelper") }
    }
    try c.encodeIfPresent(kind, forKey: "kind")
    if !features.isEmpty { try c.encode(features, forKey: "features") }
  }
}

/// What the app sends the daemon (`ClientMessage` in wire.ts).
public enum ClientMessage: Codable, Equatable, Sendable {
  case hello(token: String, protocol: Int)
  case shutdown(killSessions: Bool)
  /// A logout, restart or shutdown is under way (Electron's powerMonitor `shutdown`).
  case systemShutdown
  /// PRD F24: open this app bundle in the background at `at` unless an app is connected then; null clears it.
  case wake(at: Double?, app: String?)
  /// The app's answer to a relayed hook.
  case hookReply(rid: Int, status: Int, body: String)
  /// Replace the daemon in place with the bundled executable at `path` (the app's live upgrade). A daemon that does
  /// not know the message ignores it; one that cannot upgrade answers `refused` and keeps serving.
  case upgrade(path: String)
  case request(HostRequest)

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WireKey.self)
    let type = try c.decode(String.self, forKey: "type")
    switch type {
    case "hello":
      self = .hello(
        token: try c.decode(String.self, forKey: "token"), protocol: try c.decode(Int.self, forKey: "protocol"))
    case "shutdown": self = .shutdown(killSessions: (try? c.decode(Bool.self, forKey: "killSessions")) == true)
    case "system-shutdown": self = .systemShutdown
    case "wake":
      self = .wake(
        at: try c.decodeIfPresent(Double.self, forKey: "at"), app: try c.decodeIfPresent(String.self, forKey: "app"))
    case "hook-reply":
      self = .hookReply(
        rid: try c.decode(Int.self, forKey: "rid"), status: try c.decode(Int.self, forKey: "status"),
        body: try c.decode(String.self, forKey: "body"))
    case "upgrade":
      self = .upgrade(path: try c.decode(String.self, forKey: "path"))
    default: self = .request(try HostRequest(from: decoder))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WireKey.self)
    switch self {
    case .hello(let token, let version):
      try c.encode("hello", forKey: "type")
      try c.encode(token, forKey: "token")
      try c.encode(version, forKey: "protocol")
    case .shutdown(let killSessions):
      try c.encode("shutdown", forKey: "type")
      try c.encode(killSessions, forKey: "killSessions")
    case .systemShutdown:
      try c.encode("system-shutdown", forKey: "type")
    case .wake(let at, let app):
      try c.encode("wake", forKey: "type")
      if let at { try c.encode(at, forKey: "at") } else { try c.encodeNil(forKey: "at") }
      if let app { try c.encode(app, forKey: "app") } else { try c.encodeNil(forKey: "app") }
    case .hookReply(let rid, let status, let body):
      try c.encode("hook-reply", forKey: "type")
      try c.encode(rid, forKey: "rid")
      try c.encode(status, forKey: "status")
      try c.encode(body, forKey: "body")
    case .upgrade(let path):
      try c.encode("upgrade", forKey: "type")
      try c.encode(path, forKey: "path")
    case .request(let request): try request.encode(to: encoder)
    }
  }
}

/// What the daemon sends the app (`DaemonMessage` in wire.ts).
public enum DaemonMessage: Codable, Equatable, Sendable {
  case welcome(DaemonWelcome)
  case refused(reason: String)
  /// A hook from an agent whose session this app has attached; answered with `hook-reply`.
  case hook(rid: Int, sessionId: String, event: String, agent: String, payload: JSONValue)
  case event(HostEvent)

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WireKey.self)
    switch try c.decode(String.self, forKey: "type") {
    case "welcome": self = .welcome(try DaemonWelcome(from: decoder))
    case "refused": self = .refused(reason: try c.decode(String.self, forKey: "reason"))
    case "hook":
      self = .hook(
        rid: try c.decode(Int.self, forKey: "rid"), sessionId: try c.decode(String.self, forKey: "sessionId"),
        event: try c.decode(String.self, forKey: "event"), agent: try c.decode(String.self, forKey: "agent"),
        payload: try c.decodeIfPresent(JSONValue.self, forKey: "payload") ?? .null)
    default: self = .event(try HostEvent(from: decoder))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WireKey.self)
    switch self {
    case .welcome(let welcome):
      try c.encode("welcome", forKey: "type")
      try welcome.encode(to: encoder)
    case .refused(let reason):
      try c.encode("refused", forKey: "type")
      try c.encode(reason, forKey: "reason")
    case .hook(let rid, let sessionId, let event, let agent, let payload):
      try c.encode("hook", forKey: "type")
      try c.encode(rid, forKey: "rid")
      try c.encode(sessionId, forKey: "sessionId")
      try c.encode(event, forKey: "event")
      try c.encode(agent, forKey: "agent")
      try c.encode(EncodableJSON(payload), forKey: "payload")
    case .event(let event): try event.encode(to: encoder)
    }
  }
}

/// Splits a byte stream into frames, one per line (`LineReader` in wire.ts, on bytes: a newline byte never occurs inside
/// a UTF-8 sequence). Empty lines are skipped. Decoding the JSON is the caller's, so a frame that is not valid JSON and
/// one that is not a known message can be told apart.
public struct LineReader: Sendable {
  private var pending = Data()
  private let maxFrameBytes: Int

  public enum Failure: Error, Equatable { case frameTooLarge }

  public init(maxFrameBytes: Int = Wire.maxFrameBytes) { self.maxFrameBytes = maxFrameBytes }

  /// The complete lines in `chunk` (with whatever came before it), oldest first.
  public mutating func push(_ chunk: Data) throws(Failure) -> [Data] {
    try chunk.withUnsafeBytes { split($0) }.get()
  }

  /// The same for bytes read into a buffer the caller reuses: each line is copied out of it.
  public mutating func push(_ chunk: UnsafeRawBufferPointer) throws(Failure) -> [Data] {
    try split(chunk).get()
  }

  private mutating func split(_ chunk: UnsafeRawBufferPointer) -> Result<[Data], Failure> {
    guard let base = chunk.baseAddress else { return .success([]) }
    var lines: [Data] = []
    var start = 0
    while start < chunk.count, let hit = memchr(base + start, 0x0A, chunk.count - start) {
      let newline = base.distance(to: UnsafeRawPointer(hit))
      let line = UnsafeRawBufferPointer(rebasing: chunk[start..<newline])
      if !pending.isEmpty {
        pending.append(contentsOf: line)
        lines.append(pending)
        pending = Data()
      } else if !line.isEmpty {
        lines.append(Data(line))
      }
      start = newline + 1
    }
    if start < chunk.count {
      pending.append(contentsOf: UnsafeRawBufferPointer(rebasing: chunk[start...]))
      if pending.count > maxFrameBytes {
        pending = Data()
        return .failure(.frameTooLarge)
      }
    }
    return .success(lines)
  }
}
