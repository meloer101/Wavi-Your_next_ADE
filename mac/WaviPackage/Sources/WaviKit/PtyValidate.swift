// The checks every terminal request gets before anything acts on it: the port of src/main/pty/validate.ts (the
// payload rules: session ids, write sizes and frames, terminal sizes, acks, the spawn options with their argument,
// environment and string limits) and of src/main/pty/preflight.ts (`assertCwdExists`, `TR_CWD_MISSING`). Pure: the
// caller says what is a directory (WaviCore's `PtyPreflight` asks the disk). Replayed against Vectors/pty-validate.json
// (src/main/pty/validate.vectors.test.ts). The daemon checks session ids on its own (WaviDaemon/DiskSnapshots.swift
// `writeSnapshot`, WaviDaemon/HookServer.swift), with the same pattern.

/// A payload that does not validate; `message` is the TS's error text.
public struct PtyPayloadError: Error, Hashable, Sendable {
  public let message: String

  init(_ message: String) { self.message = message }
}

/// What a spawn request may ask for (`PtySpawnOptions` of src/shared/ipc.ts), validated.
public struct PtySpawnRequest: Hashable, Sendable {
  public var sessionId: String
  public var cwd: String
  public var cols: Int
  public var rows: Int
  public var agent: AgentKind?
  public var resumeAgentSessionId: String?
  public var command: String?
  public var args: [String]?
  public var initialPrompt: String?
  public var model: String?
  public var effort: String?
  public var addDir: String?
  public var permission: GuiPermission?
  public var dispatched: Bool
  public var leader: Bool
  /// `setup` or `run` only.
  public var script: ScriptName?
  public var env: JSRecord<String>?

  /// The TS object, in its property order (absent keys left out).
  public var json: OrderedJSON {
    .fields([
      ("sessionId", .string(sessionId)), ("cwd", .string(cwd)), ("cols", .number(Double(cols))),
      ("rows", .number(Double(rows))), ("agent", agent.map { .string($0.rawValue) }),
      ("resumeAgentSessionId", resumeAgentSessionId.map(OrderedJSON.string)),
      ("command", command.map(OrderedJSON.string)), ("args", args.map { .array($0.map(OrderedJSON.string)) }),
      ("initialPrompt", initialPrompt.map(OrderedJSON.string)), ("model", model.map(OrderedJSON.string)),
      ("effort", effort.map(OrderedJSON.string)), ("addDir", addDir.map(OrderedJSON.string)),
      ("permission", permission.map { .string($0.rawValue) }), ("dispatched", dispatched ? .bool(true) : nil),
      ("leader", leader ? .bool(true) : nil), ("script", script.map { .string($0.rawValue) }),
      ("env", env?.json { .string($0) }),
    ])
  }
}

public enum PtyValidate {
  public static let maxWriteChars = 16 * 1024 * 1024
  /// A write goes to the host in frames of at most this many UTF-16 units: in a daemon frame (JSON) a control
  /// character becomes six (`\u0001`), and the worst case has to fit in one frame.
  public static let writeFrameChars = 8 * 1024 * 1024
  static let maxString = 32 * 1024
  static let maxArgs = 256
  static let maxEnv = 256
  static let maxDimension = 1000

  /// `^[A-Za-z0-9._:-]{1,128}$`.
  public static func isSessionId(_ value: String) -> Bool {
    JSCheck.matches(value, all: JSCheck.alnum(or: "._:-"), min: 1, max: 128)
  }

  /// `^[A-Za-z_][A-Za-z0-9_]*$`.
  static func isEnvKey(_ value: String) -> Bool {
    JSCheck.matches(
      value, first: { $0 == 0x5F || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) },
      rest: JSCheck.alnum(or: "_"), maxRest: Int.max - 1)
  }

  public static func parseSessionId(_ value: OrderedJSON?) throws(PtyPayloadError) -> String {
    guard let s = value?.string, isSessionId(s) else { throw PtyPayloadError("invalid session id") }
    return s
  }

  public static func parseWriteData(_ value: OrderedJSON?) throws(PtyPayloadError) -> String {
    guard let s = value?.string, s.utf16.count <= maxWriteChars else { throw PtyPayloadError("invalid write data") }
    return s
  }

  /// `data` in pieces of at most `max` UTF-16 units, never splitting a surrogate pair (the PTY reads them in order).
  public static func writeFrames(_ data: String, max: Int = writeFrameChars) -> [String] {
    let units = Array(data.utf16)
    if units.count <= max { return [data] }
    var frames: [String] = []
    var start = 0
    while start < units.count {
      var end = min(start + max, units.count)
      let last = units[end - 1]
      if end < units.count && end - 1 > start && (0xD800...0xDBFF).contains(last) { end -= 1 }
      frames.append(JSText.string(units[start..<end]))
      start = end
    }
    return frames
  }

  public static func parseSize(_ cols: OrderedJSON?, _ rows: OrderedJSON?) throws(PtyPayloadError) -> (
    cols: Int, rows: Int
  ) {
    func valid(_ v: OrderedJSON?) -> Int? {
      guard let n = v?.number, JSCheck.isInteger(n), n >= 1, n <= Double(maxDimension) else { return nil }
      return Int(n)
    }
    guard let c = valid(cols), let r = valid(rows) else { throw PtyPayloadError("invalid terminal size") }
    return (c, r)
  }

  /// A finite count of at least 0, rounded down.
  public static func parseAckCount(_ value: OrderedJSON?) throws(PtyPayloadError) -> Double {
    guard let n = value?.number, n.isFinite, n >= 0 else { throw PtyPayloadError("invalid ack count") }
    return n.rounded(.down)
  }

  public static func parseVisible(_ value: OrderedJSON?) throws(PtyPayloadError) -> Bool {
    guard let b = value?.bool else { throw PtyPayloadError("invalid visibility") }
    return b
  }

  static func parseString(_ value: OrderedJSON?, _ name: String) throws(PtyPayloadError) -> String {
    guard let s = JSCheck.text(value, max: maxString) else { throw PtyPayloadError("invalid \(name)") }
    return s
  }

  public static func parseSpawnOptions(_ raw: OrderedJSON?) throws(PtyPayloadError) -> PtySpawnRequest {
    // `typeof raw === 'object'`: an array passes here and fails at its (missing) session id.
    let o: JSONObject
    switch raw {
    case .object(let object)?: o = object
    case .array?: o = JSONObject()
    default: throw PtyPayloadError("invalid spawn options")
    }

    let sessionId = try parseSessionId(o["sessionId"])
    let cwd = try parseString(o["cwd"], "cwd")
    let (cols, rows) = try parseSize(o["cols"], o["rows"])
    var result = PtySpawnRequest(
      sessionId: sessionId, cwd: cwd, cols: cols, rows: rows, dispatched: false, leader: false)

    if let agent = o["agent"] {
      guard let kind = agent.string.flatMap(AgentKind.init(rawValue:)) else { throw PtyPayloadError("invalid agent") }
      result.agent = kind
    }
    if let resume = o["resumeAgentSessionId"] {
      // The TS checks it a second time further down (`^[A-Za-z0-9._:-]{1,128}$`), which a safe id always passes.
      guard AgentLaunch.isSafeAgentSessionId(resume.string) else { throw PtyPayloadError("invalid resume id") }
      result.resumeAgentSessionId = resume.string
    }
    if let value = o["command"] {
      let command = try parseString(value, "command")
      if command.isEmpty { throw PtyPayloadError("invalid command") }
      result.command = command
    }
    if let value = o["args"] {
      guard let items = value.array, items.count <= maxArgs else { throw PtyPayloadError("invalid args") }
      var args: [String] = []
      for item in items { args.append(try parseString(item, "arg")) }
      result.args = args
    }
    if let value = o["initialPrompt"] {
      if result.agent == nil || result.agent == .shell { throw PtyPayloadError("a first message needs an agent") }
      result.initialPrompt = try parseString(value, "first message")
    }
    if let value = o["model"] {
      let model = try parseString(value, "model")
      if !AgentLaunch.isLaunchModel(model) { throw PtyPayloadError("invalid model") }
      result.model = model
    }
    if let value = o["effort"] {
      let effort = try parseString(value, "effort")
      if !AgentLaunch.isLaunchEffort(effort) { throw PtyPayloadError("invalid effort") }
      result.effort = effort
    }
    if let value = o["addDir"] {
      let dir = try parseString(value, "folder")
      if !dir.jsStarts(with: "/") { throw PtyPayloadError("invalid folder") }
      result.addDir = dir
    }
    if let value = o["permission"] {
      guard let permission = value.string.flatMap(GuiPermission.init(rawValue:)) else {
        throw PtyPayloadError("invalid permission")
      }
      result.permission = permission
    }
    if let value = o["dispatched"] {
      guard let on = value.bool else { throw PtyPayloadError("invalid dispatched") }
      if on { result.dispatched = true }
    }
    if let value = o["leader"] {
      guard let on = value.bool else { throw PtyPayloadError("invalid leader") }
      if on { result.leader = true }
    }
    if let value = o["script"] {
      guard let script = value.string.flatMap(ScriptName.init(rawValue:)), script == .setup || script == .run else {
        throw PtyPayloadError("invalid script")
      }
      if result.command != nil { throw PtyPayloadError("a script cannot be combined with a command") }
      result.script = script
    }
    if let value = o["env"] {
      guard let object = value.object else { throw PtyPayloadError("invalid env") }
      if object.count > maxEnv { throw PtyPayloadError("invalid env") }
      var env = JSRecord<String>()
      for (key, item) in object.entries {
        if !isEnvKey(key) { throw PtyPayloadError("invalid env key") }
        env[key] = try parseString(item, "env value")
      }
      result.env = env
    }
    return result
  }

  // MARK: - Before a terminal process starts (preflight.ts)

  /// The prefix of the error for a missing directory; the renderer's launch-issues.ts parses it.
  public static let cwdMissingCode = "TR_CWD_MISSING"

  /// `assertCwdExists`: refuses a working directory that does not exist (`~` and `~/…` are `home`'s). The PTY would
  /// quietly start in the home directory, where an agent would then work (and Codex would trust) the wrong folder.
  public static func assertCwdExists(_ cwd: String, home: String, exists: (String) -> Bool) throws(PtyPayloadError) {
    var path = cwd
    if path.jsEquals("~") {
      path = home
    } else if path.jsStarts(with: "~/") {
      path = NodePath.join(home, path.jsDropFirst(2))
    }
    if !NodePath.isAbsolute(path) || !exists(path) { throw PtyPayloadError("\(cwdMissingCode):\(cwd)") }
  }
}
