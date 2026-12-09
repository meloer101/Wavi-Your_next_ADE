// Messages exchanged between the app and the process that owns the PTYs (the pty daemon), ported from
// src/pty-host/protocol.ts with the same type names and JSON shapes. The TypeScript file is the behaviour standard until
// the native switch (PRD §6.21): a field added there is added here.
//
// Optional fields are left out of the JSON when nil, as the TS code spreads them in only when set. Agent kinds stay
// strings: the daemon passes them through and does not interpret them.

/// A spawn of a PTY session.
public struct HostSpawnRequest: Codable, Equatable, Sendable {
  public var id: String
  public var cwd: String
  public var agent: String?
  public var command: String?
  public var args: [String]?
  public var env: [String: String]?
  /// The app's environment, used as the PTY's base environment instead of the host's own.
  public var baseEnv: [String: String]?
  /// Hooks-only settings file for `claude --settings`.
  public var claudeSettingsPath: String?
  /// `-c` override values for `codex`.
  public var codexConfig: [String]?
  /// Relaunch the agent into this earlier conversation.
  public var resumeAgentSessionId: String?
  public var cols: Int
  public var rows: Int

  public init(
    id: String, cwd: String, agent: String? = nil, command: String? = nil, args: [String]? = nil,
    env: [String: String]? = nil, baseEnv: [String: String]? = nil, claudeSettingsPath: String? = nil,
    codexConfig: [String]? = nil, resumeAgentSessionId: String? = nil, cols: Int, rows: Int
  ) {
    self.id = id
    self.cwd = cwd
    self.agent = agent
    self.command = command
    self.args = args
    self.env = env
    self.baseEnv = baseEnv
    self.claudeSettingsPath = claudeSettingsPath
    self.codexConfig = codexConfig
    self.resumeAgentSessionId = resumeAgentSessionId
    self.cols = cols
    self.rows = rows
  }
}

/// Starts an agent with piped stdio (a GUI session, PRD F23); its stdout is read as lines.
public struct HostPipeSpawnRequest: Codable, Equatable, Sendable {
  public var id: String
  public var cwd: String
  public var agent: String?
  public var command: String
  public var args: [String]
  public var env: [String: String]?
  public var baseEnv: [String: String]?

  public init(
    id: String, cwd: String, agent: String? = nil, command: String, args: [String], env: [String: String]? = nil,
    baseEnv: [String: String]? = nil
  ) {
    self.id = id
    self.cwd = cwd
    self.agent = agent
    self.command = command
    self.args = args
    self.env = env
    self.baseEnv = baseEnv
  }
}

/// A live session's screen as the host's headless mirror sees it.
public struct HostScreen: Codable, Equatable, Sendable {
  /// Scrollback + screen; an active alternate screen comes after `\u{1b}[?1049h\u{1b}[H`.
  public var data: String
  public var cols: Int
  public var rows: Int
  /// Escape sequences that put the program's input modes (mouse, bracketed paste, …) back.
  public var modes: String
  /// Last OSC 0/2 title.
  public var title: String?

  public init(data: String, cols: Int, rows: Int, modes: String, title: String? = nil) {
    self.data = data
    self.cols = cols
    self.rows = rows
    self.modes = modes
    self.title = title
  }
}

/// A hook event the pty daemon answered itself because no app was attached to the session (PRD §6.8).
public struct HookJournalEntry: Codable, Equatable, Sendable {
  public var event: String
  public var agent: String
  /// Parsed body; null when it was too large to keep.
  public var payload: JSONValue
  public var at: Double

  public init(event: String, agent: String, payload: JSONValue, at: Double) {
    self.event = event
    self.agent = agent
    self.payload = payload
    self.at = at
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WireKey.self)
    event = try c.decode(String.self, forKey: "event")
    agent = try c.decode(String.self, forKey: "agent")
    payload = try c.decodeIfPresent(JSONValue.self, forKey: "payload") ?? .null
    at = try c.decode(Double.self, forKey: "at")
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WireKey.self)
    try c.encode(event, forKey: "event")
    try c.encode(agent, forKey: "agent")
    try c.encode(EncodableJSON(payload), forKey: "payload")
    try c.encode(at, forKey: "at")
  }
}

/// How a session's process ended: `{ exitCode, signal? }` in the TS types.
public struct HostExit: Codable, Equatable, Sendable {
  public var exitCode: Int
  public var signal: Int?

  public init(exitCode: Int, signal: Int? = nil) {
    self.exitCode = exitCode
    self.signal = signal
  }
}

/// How a pipe session's process ended, with the last few KB of its stderr.
public struct HostPipeExit: Codable, Equatable, Sendable {
  public var exitCode: Int
  public var signal: Int?
  public var stderr: String

  public init(exitCode: Int, signal: Int? = nil, stderr: String) {
    self.exitCode = exitCode
    self.signal = signal
    self.stderr = stderr
  }
}

/// One session the host holds, as listed for a client that (re)connects.
public struct HostSessionInfo: Codable, Equatable, Sendable {
  public var id: String
  public var pid: Int
  public var agent: String?
  /// Set when the process exited while no client was attached (the session is kept to show its last screen).
  public var exit: HostExit?
  /// A pipe session (GUI, PRD F23) rather than a PTY.
  public var pipe: Bool?

  public init(id: String, pid: Int, agent: String? = nil, exit: HostExit? = nil, pipe: Bool? = nil) {
    self.id = id
    self.pid = pid
    self.agent = agent
    self.exit = exit
    self.pipe = pipe
  }
}

/// Answer to `attach`: everything up to `seq` is in `screen`; data events after it continue the stream.
public struct HostAttached: Codable, Equatable, Sendable {
  public var id: String
  public var pid: Int
  public var seq: Int
  public var screen: HostScreen
  public var exit: HostExit?
  /// Hook events missed while detached, oldest first (filled in by the daemon).
  public var hooks: [HookJournalEntry]?

  public init(
    id: String, pid: Int, seq: Int, screen: HostScreen, exit: HostExit? = nil, hooks: [HookJournalEntry]? = nil
  ) {
    self.id = id
    self.pid = pid
    self.seq = seq
    self.screen = screen
    self.exit = exit
    self.hooks = hooks
  }
}

/// Answer to `pipe-attach`: the lines the host kept, then `pipe-line` events continue after `seq`.
public struct HostPipeAttached: Codable, Equatable, Sendable {
  public var id: String
  public var pid: Int
  public var seq: Int
  public var lines: [String]
  public var truncated: Bool
  public var exit: HostPipeExit?
  public var hooks: [HookJournalEntry]?
  /// Requests whose response went to stdin, oldest first. Absent from older hosts.
  public var answered: [String]?

  public init(
    id: String, pid: Int, seq: Int, lines: [String], truncated: Bool, exit: HostPipeExit? = nil,
    hooks: [HookJournalEntry]? = nil, answered: [String]? = nil
  ) {
    self.id = id
    self.pid = pid
    self.seq = seq
    self.lines = lines
    self.truncated = truncated
    self.exit = exit
    self.hooks = hooks
    self.answered = answered
  }
}

/// A request from the app to the host (`HostRequest` in protocol.ts); `type` names the case.
public enum HostRequest: Codable, Equatable, Sendable {
  case spawn(HostSpawnRequest)
  case write(id: String, data: String)
  case resize(id: String, cols: Int, rows: Int)
  case kill(id: String)
  /// The renderer finished parsing `count` UTF-16 units of output (flow control).
  case ack(id: String, count: Int)
  /// Whether a pane shows the session.
  case visible(id: String, visible: Bool)
  /// Stream this session to the client again, starting with a snapshot of its screen.
  case attach(id: String)
  /// Stop streaming this session; it keeps running.
  case detach(id: String)
  /// Answered with `sessions`.
  case list
  case killAll
  case pipeSpawn(HostPipeSpawnRequest)
  /// One line to the agent's stdin (the host adds the newline).
  case pipeWrite(id: String, line: String)
  case pipeAttach(id: String)

  /// The wire names of every request type, as the TS daemon's REQUEST_TYPES.
  public static let types: Set<String> = [
    "spawn", "write", "resize", "kill", "ack", "visible", "attach", "detach", "list", "killAll", "pipe-spawn",
    "pipe-write", "pipe-attach",
  ]

  public var type: String {
    switch self {
    case .spawn: "spawn"
    case .write: "write"
    case .resize: "resize"
    case .kill: "kill"
    case .ack: "ack"
    case .visible: "visible"
    case .attach: "attach"
    case .detach: "detach"
    case .list: "list"
    case .killAll: "killAll"
    case .pipeSpawn: "pipe-spawn"
    case .pipeWrite: "pipe-write"
    case .pipeAttach: "pipe-attach"
    }
  }

  /// The session the request is about; nil for `list` and `killAll`.
  public var id: String? {
    switch self {
    case .spawn(let r): r.id
    case .pipeSpawn(let r): r.id
    case .write(let id, _), .resize(let id, _, _), .kill(let id), .ack(let id, _), .visible(let id, _),
      .attach(let id), .detach(let id), .pipeWrite(let id, _), .pipeAttach(let id):
      id
    case .list, .killAll: nil
    }
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WireKey.self)
    let type = try c.decode(String.self, forKey: "type")
    func id() throws -> String { try c.decode(String.self, forKey: "id") }
    switch type {
    case "spawn": self = .spawn(try HostSpawnRequest(from: decoder))
    case "write": self = .write(id: try id(), data: try c.decode(String.self, forKey: "data"))
    case "resize":
      self = .resize(
        id: try id(), cols: try c.decode(Int.self, forKey: "cols"), rows: try c.decode(Int.self, forKey: "rows"))
    case "kill": self = .kill(id: try id())
    case "ack": self = .ack(id: try id(), count: try c.decode(Int.self, forKey: "count"))
    case "visible": self = .visible(id: try id(), visible: try c.decode(Bool.self, forKey: "visible"))
    case "attach": self = .attach(id: try id())
    case "detach": self = .detach(id: try id())
    case "list": self = .list
    case "killAll": self = .killAll
    case "pipe-spawn": self = .pipeSpawn(try HostPipeSpawnRequest(from: decoder))
    case "pipe-write": self = .pipeWrite(id: try id(), line: try c.decode(String.self, forKey: "line"))
    case "pipe-attach": self = .pipeAttach(id: try id())
    default:
      throw DecodingError.dataCorruptedError(forKey: "type", in: c, debugDescription: "unknown request type \(type)")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WireKey.self)
    try c.encode(type, forKey: "type")
    switch self {
    case .spawn(let r): try r.encode(to: encoder)
    case .pipeSpawn(let r): try r.encode(to: encoder)
    case .write(let id, let data):
      try c.encode(id, forKey: "id")
      try c.encode(data, forKey: "data")
    case .resize(let id, let cols, let rows):
      try c.encode(id, forKey: "id")
      try c.encode(cols, forKey: "cols")
      try c.encode(rows, forKey: "rows")
    case .ack(let id, let count):
      try c.encode(id, forKey: "id")
      try c.encode(count, forKey: "count")
    case .visible(let id, let visible):
      try c.encode(id, forKey: "id")
      try c.encode(visible, forKey: "visible")
    case .pipeWrite(let id, let line):
      try c.encode(id, forKey: "id")
      try c.encode(line, forKey: "line")
    case .kill(let id), .attach(let id), .detach(let id), .pipeAttach(let id):
      try c.encode(id, forKey: "id")
    case .list, .killAll:
      break
    }
  }
}

/// An event from the host to the app (`HostEvent` in protocol.ts).
public enum HostEvent: Codable, Equatable, Sendable {
  case spawned(id: String, pid: Int)
  case spawnError(id: String, message: String)
  /// `seq`: the session's output position (UTF-16 units) at the end of this chunk.
  case data(id: String, data: String, seq: Int)
  case exit(id: String, exit: HostExit)
  case attached(HostAttached)
  case attachMiss(id: String)
  case sessions([HostSessionInfo])
  case pipeSpawned(id: String, pid: Int)
  /// One stdout line; `seq` counts lines since spawn.
  case pipeLine(id: String, line: String, seq: Int)
  case pipeExit(id: String, exit: HostPipeExit)
  case pipeAttached(HostPipeAttached)

  public static let types: Set<String> = [
    "spawned", "spawn-error", "data", "exit", "attached", "attach-miss", "sessions", "pipe-spawned", "pipe-line",
    "pipe-exit", "pipe-attached",
  ]

  public var type: String {
    switch self {
    case .spawned: "spawned"
    case .spawnError: "spawn-error"
    case .data: "data"
    case .exit: "exit"
    case .attached: "attached"
    case .attachMiss: "attach-miss"
    case .sessions: "sessions"
    case .pipeSpawned: "pipe-spawned"
    case .pipeLine: "pipe-line"
    case .pipeExit: "pipe-exit"
    case .pipeAttached: "pipe-attached"
    }
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WireKey.self)
    let type = try c.decode(String.self, forKey: "type")
    func id() throws -> String { try c.decode(String.self, forKey: "id") }
    switch type {
    case "spawned": self = .spawned(id: try id(), pid: try c.decode(Int.self, forKey: "pid"))
    case "spawn-error": self = .spawnError(id: try id(), message: try c.decode(String.self, forKey: "message"))
    case "data":
      self = .data(
        id: try id(), data: try c.decode(String.self, forKey: "data"), seq: try c.decode(Int.self, forKey: "seq"))
    case "exit": self = .exit(id: try id(), exit: try HostExit(from: decoder))
    case "attached": self = .attached(try HostAttached(from: decoder))
    case "attach-miss": self = .attachMiss(id: try id())
    case "sessions": self = .sessions(try c.decode([HostSessionInfo].self, forKey: "sessions"))
    case "pipe-spawned": self = .pipeSpawned(id: try id(), pid: try c.decode(Int.self, forKey: "pid"))
    case "pipe-line":
      self = .pipeLine(
        id: try id(), line: try c.decode(String.self, forKey: "line"), seq: try c.decode(Int.self, forKey: "seq"))
    case "pipe-exit": self = .pipeExit(id: try id(), exit: try HostPipeExit(from: decoder))
    case "pipe-attached": self = .pipeAttached(try HostPipeAttached(from: decoder))
    default:
      throw DecodingError.dataCorruptedError(forKey: "type", in: c, debugDescription: "unknown event type \(type)")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WireKey.self)
    try c.encode(type, forKey: "type")
    switch self {
    case .spawned(let id, let pid), .pipeSpawned(let id, let pid):
      try c.encode(id, forKey: "id")
      try c.encode(pid, forKey: "pid")
    case .spawnError(let id, let message):
      try c.encode(id, forKey: "id")
      try c.encode(message, forKey: "message")
    case .data(let id, let data, let seq):
      try c.encode(id, forKey: "id")
      try c.encode(data, forKey: "data")
      try c.encode(seq, forKey: "seq")
    case .exit(let id, let exit):
      try c.encode(id, forKey: "id")
      try exit.encode(to: encoder)
    case .attached(let attached): try attached.encode(to: encoder)
    case .attachMiss(let id): try c.encode(id, forKey: "id")
    case .sessions(let sessions): try c.encode(sessions, forKey: "sessions")
    case .pipeLine(let id, let line, let seq):
      try c.encode(id, forKey: "id")
      try c.encode(line, forKey: "line")
      try c.encode(seq, forKey: "seq")
    case .pipeExit(let id, let exit):
      try c.encode(id, forKey: "id")
      try exit.encode(to: encoder)
    case .pipeAttached(let attached): try attached.encode(to: encoder)
    }
  }
}

/// A JSON object key given by its name.
struct WireKey: CodingKey, ExpressibleByStringLiteral {
  var stringValue: String
  var intValue: Int? { nil }
  init(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { nil }
  init(stringLiteral value: String) { stringValue = value }
}

/// Writes a JSONValue (decodable only, JSONValue.swift) back out.
struct EncodableJSON: Encodable {
  let value: JSONValue
  init(_ value: JSONValue) { self.value = value }

  func encode(to encoder: Encoder) throws {
    switch value {
    case .object(let object):
      var c = encoder.container(keyedBy: WireKey.self)
      for (key, item) in object { try c.encode(EncodableJSON(item), forKey: WireKey(stringValue: key)) }
    case .array(let array):
      var c = encoder.unkeyedContainer()
      for item in array { try c.encode(EncodableJSON(item)) }
    default:
      var c = encoder.singleValueContainer()
      switch value {
      case .null: try c.encodeNil()
      case .bool(let b): try c.encode(b)
      case .number(let n): try c.encode(n)
      case .string(let s): try c.encode(s)
      case .object, .array: break
      }
    }
  }
}
