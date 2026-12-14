// User settings (PRD §4 F7), `<userData>/settings.json`: the port of src/shared/settings.ts. Sanitizing never
// fails: unknown or invalid values fall back to the defaults, so a hand-edited file cannot break the app. `json` gives
// the bytes the TS app writes (`JSON.stringify(settings, null, 2)`). Replayed against Vectors/settings.json.

public struct AppSettings: Hashable, Sendable {
  public enum Language: String, Hashable, Sendable {
    case system, zh, en
  }

  public enum Theme: String, Hashable, Sendable {
    case system, dark, light
  }

  /// 对话宽度 (PRD F23 v1.127): the chat column's width; `full` fills the card.
  public enum ChatWidth: String, Hashable, Sendable {
    case narrow, medium, wide, full
  }

  /// 设置 · 外观 · 对话: how GUI sessions read.
  public struct Chat: Hashable, Sendable {
    public var width: ChatWidth
    /// 300, 400 or 500.
    public var fontWeight: Int
    /// px
    public var fontSize: Double
  }

  /// 设置 · 外观 (PRD v1.263, v1.267).
  public struct Appearance: Hashable, Sendable {
    public var language: Language
    public var theme: Theme
    /// Latin monospace family for the terminal.
    public var latinFont: String
    /// CJK family placed right after latinFont in the stack.
    public var cjkFont: String
    /// Terminal font size, px.
    public var fontSize: Double
    /// Terminal line height as a multiple of fontSize.
    public var lineHeight: Double
    public var ligatures: Bool
    public var screenReader: Bool
    public var chat: Chat
  }

  /// Which CLI writes the commit message and the PR text (PRD F16 v1.257).
  public enum Writer: String, Hashable, Sendable {
    case auto, claude, codex
  }

  /// 设置 · 自动化 · PR (PRD F16 v1.63).
  public struct Pr: Hashable, Sendable {
    public var evidence: Bool
    public var writer: Writer
    public var writerClaudeModel: String
    public var writerCodexModel: String
    public var writeOnOpen: Bool
  }

  /// 设置 · 自动化 · 派活 (PRD F21 v1.66).
  public struct Dispatch: Hashable, Sendable {
    public var tools: Bool
    public var autoApprove: Bool
    public var leader: Bool
  }

  /// 设置 · 手机 (PRD F22).
  public struct Remote: Hashable, Sendable {
    public var enabled: Bool
    public var port: Double
    public var push: Bool
  }

  /// 设置 · 自动化 · 定时任务 (PRD F24).
  public struct Schedules: Hashable, Sendable {
    public var paused: Bool
    public var whileClosed: Bool
    public var openAtLogin: Bool
    public var agents: Bool
  }

  public var appearance: Appearance
  /// TR_PORT blocks (PRD F4): worktree n gets `base + 10n` … `+ 9`.
  public var portBase: Double
  /// Archive a worktree once its merge chain reaches 归档 (PRD F15).
  public var archiveAfterMerge: Bool
  /// A plan window crossed 75 % / 90 % / used up (PRD F11).
  public var usageAlerts: Bool
  public var pr: Pr
  public var dispatch: Dispatch
  public var remote: Remote
  public var schedules: Schedules
  /// Keep the Mac from idle-sleeping while Wavi runs (PRD v1.238).
  public var keepAwake: Bool

  public static let defaultPortBase = 41000.0
  public static let portBaseRange = 1024.0...65000.0
  public static let defaultRemotePort = 7429.0
  public static let fontSizeRange = 9.0...28.0
  public static let lineHeightRange = 1.0...2.2
  public static let fontNameMax = 120
  public static let chatFontSizeRange = 12.0...18.0

  public static let defaults = AppSettings(
    appearance: Appearance(
      language: .system, theme: .system, latinFont: "JetBrains Mono Variable", cjkFont: "PingFang SC", fontSize: 13,
      // xterm multiplies the font's own line height: 1 is what a normal terminal shows.
      lineHeight: 1, ligatures: false, screenReader: false, chat: Chat(width: .narrow, fontWeight: 400, fontSize: 13)),
    portBase: defaultPortBase, archiveAfterMerge: false, usageAlerts: true,
    pr: Pr(evidence: true, writer: .auto, writerClaudeModel: "haiku", writerCodexModel: "", writeOnOpen: false),
    dispatch: Dispatch(tools: true, autoApprove: false, leader: false),
    remote: Remote(enabled: false, port: defaultRemotePort, push: true),
    schedules: Schedules(paused: false, whileClosed: true, openAtLogin: false, agents: true), keepAwake: true)

  // MARK: Sanitizing

  /// `typeof v === 'object' && v !== null`: an array counts, with none of the named fields.
  static func section(_ value: OrderedJSON?) -> JSONObject {
    value?.object ?? JSONObject()
  }

  static func isObject(_ value: OrderedJSON?) -> Bool {
    switch value {
    case .object, .array: true
    default: false
    }
  }

  static func num(_ value: OrderedJSON?, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
    guard let n = JSCheck.finite(value) else { return fallback }
    return Swift.min(range.upperBound, Swift.max(range.lowerBound, n))
  }

  static func str(_ value: OrderedJSON?, _ fallback: String, _ max: Int) -> String {
    guard let s = value?.string else { return fallback }
    let trimmed = JSText.trim(s)
    return trimmed.isEmpty || trimmed.utf16.count > max ? fallback : trimmed
  }

  static func bool(_ value: OrderedJSON?, _ fallback: Bool) -> Bool { value?.bool ?? fallback }

  /// `^[A-Za-z0-9._:@/-]{1,64}$`, or empty (the CLI's own model).
  static func modelId(_ value: OrderedJSON?, _ fallback: String) -> String {
    guard let s = value?.string else { return fallback }
    return s.isEmpty || JSCheck.matches(s, all: JSCheck.alnum(or: "._:@/-"), min: 1, max: 64) ? s : fallback
  }

  /// Any JSON value → valid settings.
  public static func sanitize(_ raw: OrderedJSON?) -> AppSettings {
    let d = defaults
    let v = section(raw)
    let a = section(v["appearance"])
    let chat = section(a["chat"])
    let pr = section(v["pr"])
    let dp = section(v["dispatch"])
    let rm = section(v["remote"])
    let sc = section(v["schedules"])
    let port = rm["port"]?.number.flatMap { JSCheck.isInteger($0) && $0 >= 1024 && $0 <= 65535 ? $0 : nil }
    return AppSettings(
      appearance: Appearance(
        language: a["language"]?.string.flatMap(Language.init(rawValue:)) ?? d.appearance.language,
        theme: a["theme"]?.string.flatMap(Theme.init(rawValue:)) ?? d.appearance.theme,
        latinFont: str(a["latinFont"], d.appearance.latinFont, fontNameMax),
        cjkFont: str(a["cjkFont"], d.appearance.cjkFont, fontNameMax),
        fontSize: JSCheck.round(num(a["fontSize"], d.appearance.fontSize, fontSizeRange)),
        lineHeight: JSCheck.round(num(a["lineHeight"], d.appearance.lineHeight, lineHeightRange) * 100) / 100,
        ligatures: bool(a["ligatures"], d.appearance.ligatures),
        screenReader: bool(a["screenReader"], d.appearance.screenReader),
        chat: Chat(
          width: chat["width"]?.string.flatMap(ChatWidth.init(rawValue:)) ?? d.appearance.chat.width,
          fontWeight: chat["fontWeight"]?.number.flatMap { [300, 400, 500].contains($0) ? Int($0) : nil }
            ?? d.appearance.chat.fontWeight,
          fontSize: JSCheck.round(num(chat["fontSize"], d.appearance.chat.fontSize, chatFontSizeRange)))),
      portBase: JSCheck.round(num(section(v["ports"])["base"], defaultPortBase, portBaseRange)),
      archiveAfterMerge: bool(section(v["archive"])["afterMerge"], d.archiveAfterMerge),
      usageAlerts: bool(section(v["alerts"])["usage"], d.usageAlerts),
      pr: Pr(
        evidence: bool(pr["evidence"], d.pr.evidence),
        // `auto`, and the old value `session`, are not an agent: both read as `auto`.
        writer: pr["writer"]?.string.flatMap { $0 == "claude" || $0 == "codex" ? Writer(rawValue: $0) : nil }
          ?? d.pr.writer,
        writerClaudeModel: modelId(pr["writerClaudeModel"], d.pr.writerClaudeModel),
        writerCodexModel: modelId(pr["writerCodexModel"], d.pr.writerCodexModel),
        writeOnOpen: bool(pr["writeOnOpen"], d.pr.writeOnOpen)),
      dispatch: Dispatch(
        tools: bool(dp["tools"], d.dispatch.tools), autoApprove: bool(dp["autoApprove"], d.dispatch.autoApprove),
        leader: bool(dp["leader"], d.dispatch.leader)),
      remote: Remote(
        enabled: bool(rm["enabled"], d.remote.enabled), port: port ?? d.remote.port,
        push: bool(rm["push"], d.remote.push)),
      schedules: Schedules(
        paused: bool(sc["paused"], d.schedules.paused), whileClosed: bool(sc["whileClosed"], d.schedules.whileClosed),
        openAtLogin: bool(sc["openAtLogin"], d.schedules.openAtLogin), agents: bool(sc["agents"], d.schedules.agents)),
      keepAwake: bool(section(v["power"])["keepAwake"], d.keepAwake))
  }

  /// Applies a (possibly untrusted) patch and re-sanitizes the result: each section merges one level deep (the
  /// appearance's `chat` one level deeper), so an invalid value in a patch falls back to the default, not the current.
  public func applying(_ patch: OrderedJSON?) -> AppSettings {
    let p = Self.section(patch)
    var next = json.object!
    for key in ["appearance", "ports", "archive", "alerts", "pr", "dispatch", "remote", "schedules", "power"] {
      guard Self.isObject(p[key]) else { continue }
      let change = Self.section(p[key])
      var merged = next[key]!.object!
      for (k, value) in change.entries { merged[k] = value }
      if key == "appearance" {
        let current = json["appearance"]!["chat"]!.object!
        if Self.isObject(change["chat"]) {
          var chat = current
          for (k, value) in Self.section(change["chat"]).entries { chat[k] = value }
          merged["chat"] = .object(chat)
        } else {
          merged["chat"] = .object(current)
        }
      }
      next[key] = .object(merged)
    }
    return Self.sanitize(.object(next))
  }

  // MARK: Writing

  public var json: OrderedJSON {
    let a = appearance
    return .fields([
      ("version", .number(1)),
      (
        "appearance",
        .fields([
          ("language", .string(a.language.rawValue)), ("theme", .string(a.theme.rawValue)),
          ("latinFont", .string(a.latinFont)), ("cjkFont", .string(a.cjkFont)), ("fontSize", .number(a.fontSize)),
          ("lineHeight", .number(a.lineHeight)), ("ligatures", .bool(a.ligatures)),
          ("screenReader", .bool(a.screenReader)),
          (
            "chat",
            .fields([
              ("width", .string(a.chat.width.rawValue)), ("fontWeight", .number(Double(a.chat.fontWeight))),
              ("fontSize", .number(a.chat.fontSize)),
            ])
          ),
        ])
      ),
      ("ports", .fields([("base", .number(portBase))])),
      ("archive", .fields([("afterMerge", .bool(archiveAfterMerge))])),
      ("alerts", .fields([("usage", .bool(usageAlerts))])),
      (
        "pr",
        .fields([
          ("evidence", .bool(pr.evidence)), ("writer", .string(pr.writer.rawValue)),
          ("writerClaudeModel", .string(pr.writerClaudeModel)), ("writerCodexModel", .string(pr.writerCodexModel)),
          ("writeOnOpen", .bool(pr.writeOnOpen)),
        ])
      ),
      (
        "dispatch",
        .fields([
          ("tools", .bool(dispatch.tools)), ("autoApprove", .bool(dispatch.autoApprove)),
          ("leader", .bool(dispatch.leader)),
        ])
      ),
      (
        "remote",
        .fields([("enabled", .bool(remote.enabled)), ("port", .number(remote.port)), ("push", .bool(remote.push))])
      ),
      (
        "schedules",
        .fields([
          ("paused", .bool(schedules.paused)), ("whileClosed", .bool(schedules.whileClosed)),
          ("openAtLogin", .bool(schedules.openAtLogin)), ("agents", .bool(schedules.agents)),
        ])
      ),
      ("power", .fields([("keepAwake", .bool(keepAwake))])),
    ])
  }

  /// The bytes the TS main process writes to settings.json.
  public var fileText: String { json.stringify(indent: 2) }
}
