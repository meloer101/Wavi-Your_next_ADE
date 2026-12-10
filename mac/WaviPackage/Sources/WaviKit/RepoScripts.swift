// A repository's own scripts (PRD F4 · 脚本与端口), the port of src/shared/repo-scripts.ts: `.tr/settings.toml`,
// committed with the code, names a `setup` script (run in the visible terminal of every new worktree before the agent
// starts), a `run` script (the session header's Run button), an optional `test` script (the merge sheet, before 合并)
// and an `archive` script (F15). Pure: parsing, validation, what an approval covers, the app-owned store of approvals
// and port blocks. Unknown keys are ignored so the file can grow. Also the texts src/main/repo-scripts.ts shows.
// Replayed against Vectors/repo-scripts.json (src/shared/repo-scripts.vectors.test.ts) and repo-scripts-main.json.

public enum ScriptName: String, CaseIterable, Sendable {
  case setup
  case run
  case archive
  case test

  /// The original three. An approval of a file with no `test` key is hashed from these alone, so adding `test` to
  /// the parser does not make every existing approval ask again.
  public static let approvedAlways: [ScriptName] = [.setup, .run, .archive]
}

/// Each present script is non-empty shell text (an array in the file is joined with newlines).
public struct RepoScripts: Equatable, Sendable {
  public var setup: String?
  public var run: String?
  public var archive: String?
  public var test: String?

  public init(setup: String? = nil, run: String? = nil, archive: String? = nil, test: String? = nil) {
    self.setup = setup
    self.run = run
    self.archive = archive
    self.test = test
  }

  public subscript(name: ScriptName) -> String? {
    get {
      switch name {
      case .setup: setup
      case .run: run
      case .archive: archive
      case .test: test
      }
    }
    set {
      switch name {
      case .setup: setup = newValue
      case .run: run = newValue
      case .archive: archive = newValue
      case .test: test = newValue
      }
    }
  }
}

public struct RepoSettings: Equatable, Sendable {
  public var scripts: RepoScripts
  /// What was wrong with the file, as UI copy; the parts that were fine still count.
  public var problems: [String]

  public init(scripts: RepoScripts = RepoScripts(), problems: [String] = []) {
    self.scripts = scripts
    self.problems = problems
  }
}

/// The confirmation sheet before a repository's scripts run for the first time (or after they changed).
public struct ScriptApprovalPrompt: Equatable, Sendable {
  public var message: String
  public var detail: String
  public var confirmLabel: String
  public var cancelLabel: String
}

extension RepoScripts {
  /// Relative to the worktree's top level.
  public static let settingsFile = ".tr/settings.toml"
  /// Bigger files are not read at all.
  public static let maxSettingsBytes = 64 * 1024
  public static let maxScriptChars = 16 * 1024
  static let maxScriptLines = 200
  static let detailScriptChars = 600

  /// `.tr/settings.toml` → the scripts it names. Only `[scripts]` `setup` / `run` / `archive` / `test` are read, each
  /// a string or an array of strings; anything else in the file is ignored. A file that is not TOML has no scripts.
  public static func parseSettings(_ text: String, lang: Lang) -> RepoSettings {
    let root: TomlTable
    do {
      root = try Toml.parse(text)
    } catch {
      return RepoSettings(problems: [badLine(settingsFile, line: error.line, reason: error.reason, lang: lang)])
    }
    guard let value = root["scripts"] else { return RepoSettings() }
    guard case .table(let table) = value else { return RepoSettings(problems: [notTable(lang)]) }
    var settings = RepoSettings()
    for name in ScriptName.allCases {
      guard let value = table[name.rawValue] else { continue }
      if let script = scriptValue(name, value, &settings.problems, lang) { settings.scripts[name] = script }
    }
    return settings
  }

  private static func scriptValue(_ name: ScriptName, _ value: TomlValue, _ problems: inout [String], _ lang: Lang)
    -> String?
  {
    let text: String
    switch value {
    case .string(let s): text = s
    case .array(let items) where items.count <= maxScriptLines:
      var lines: [String] = []
      for item in items {
        guard case .string(let line) = item else {
          problems.append(notString(name, lang))
          return nil
        }
        lines.append(line)
      }
      text = lines.joined(separator: "\n")
    default:
      problems.append(notString(name, lang))
      return nil
    }
    if text.utf16.contains(0) {
      problems.append(badChars(name, lang))
      return nil
    }
    if text.utf16.count > maxScriptChars {
      problems.append(tooLong(name, max: maxScriptChars, lang))
      return nil
    }
    let trimmed = text.jsTrimmed
    return trimmed.isEmpty ? nil : trimmed
  }

  /// What an approval covers, in a fixed order (`JSON.stringify` of `[name, script | null]` pairs). Approving once
  /// covers every script together; changing any of them (not other keys, comments or formatting) asks again. `test`
  /// is appended only when the file defines it, so repos approved before `test` existed are not asked again.
  public var approvalInput: String {
    var entries = ScriptName.approvedAlways.map { name in
      OrderedJSON.array([.string(name.rawValue), self[name].map(OrderedJSON.string) ?? .null])
    }
    if let test { entries.append(.array([.string(ScriptName.test.rawValue), .string(test)])) }
    return OrderedJSON.array(entries).stringify()
  }

  /// The confirmation sheet's text: every command the approval lets run, each shortened if very long.
  public func approvalDetail(_ lang: Lang) -> String {
    let blocks = ScriptName.allCases.compactMap { name -> String? in
      guard let text = self[name] else { return nil }
      let shown = text.jsLength > Self.detailScriptChars ? text.jsSlice(0, Self.detailScriptChars) + "…" : text
      return Self.scriptBlock(name.rawValue, when: Self.when(name, lang), shown: shown, lang)
    }
    return blocks.joined(separator: "\n\n") + "\n\n" + Self.footer(Self.settingsFile, lang)
  }

  /// The sheet src/main/repo-scripts.ts's `approve` shows: `repo` is the repository's folder name.
  public func approvalPrompt(repo: String, _ lang: Lang) -> ScriptApprovalPrompt {
    ScriptApprovalPrompt(
      message: localized("运行仓库 \(repo) 的脚本？", lang), detail: approvalDetail(lang),
      confirmLabel: localized("运行", lang), cancelLabel: localized("不运行", lang))
  }

  // MARK: Texts

  static func notString(_ name: ScriptName, _ lang: Lang) -> String {
    localized("scripts.\(name.rawValue) 应该是字符串或字符串数组", lang)
  }

  static func badChars(_ name: ScriptName, _ lang: Lang) -> String {
    localized("scripts.\(name.rawValue) 含有不能用的字符", lang)
  }

  static func tooLong(_ name: ScriptName, max: Int, _ lang: Lang) -> String {
    localized("scripts.\(name.rawValue) 太长（最多 \(String(max)) 个字符）", lang)
  }

  static func badLine(_ file: String, line: Int, reason: String, lang: Lang) -> String {
    reason.isEmpty
      ? localized("\(file) 第 \(String(line)) 行格式不对", lang)
      : localized("\(file) 第 \(String(line)) 行格式不对（\(reason)）", lang)
  }

  static func notTable(_ lang: Lang) -> String { localized("scripts 应该是一个表（[scripts]）", lang) }

  static func when(_ name: ScriptName, _ lang: Lang) -> String {
    switch name {
    case .archive: localized("（归档时）", lang)
    case .test: localized("（合并前）", lang)
    case .setup, .run: ""
    }
  }

  static func scriptBlock(_ name: String, when: String, shown: String, _ lang: Lang) -> String {
    localized("\(name)\(when)：\n\(shown)", lang)
  }

  static func footer(_ file: String, _ lang: Lang) -> String {
    localized("这些命令来自仓库里的 \(file)，会在 worktree 里运行。内容改变后会再问一次。", lang)
  }

  /// readRepoSettings (src/main/repo-scripts.ts): the settings path is something other than a file.
  public static func notAFile(_ lang: Lang) -> String { localized("\(settingsFile) 不是文件", lang) }

  /// readRepoSettings: the file is over `maxSettingsBytes`.
  public static func tooLarge(_ lang: Lang) -> String { localized("\(settingsFile) 太大（最多 64 KB）", lang) }
}

// MARK: - The store main keeps in <userData>/repo-scripts.json

public struct RepoScriptsStore: Hashable, Sendable {
  /// Repository key (its git common dir) → hashes of approved scripts (strings), newest first. Several, so worktrees
  /// on branches with different scripts do not ask again each time.
  public var approvals: JSONObject
  /// Worktree folder → port block index (a number).
  public var ports: JSONObject

  public init(approvals: JSONObject = JSONObject(), ports: JSONObject = JSONObject()) {
    self.approvals = approvals
    self.ports = ports
  }

  static let maxKey = 4096
  /// Approved versions remembered per repository.
  public static let maxApprovals = 20

  public func hashes(_ key: String) -> [String] { approvals[key]?.array?.compactMap(\.string) ?? [] }

  /// `{ version: 1, approvals, ports }`.
  public var json: OrderedJSON {
    .object(JSONObject([("version", .number(1)), ("approvals", .object(approvals)), ("ports", .object(ports))]))
  }

  /// The file's text: `JSON.stringify(store, null, 2)`.
  public var fileText: String { json.stringify(indent: 2) }

  /// `hash` first, then the older approvals, at most `maxApprovals`.
  public static func withApproval(_ approved: [String]?, _ hash: String) -> [String] {
    Array(([hash] + (approved ?? []).filter { !$0.jsEquals(hash) }).prefix(maxApprovals))
  }

  /// Any JSON value → a valid store (bad entries dropped, duplicate port blocks keep the first).
  public static func sanitize(_ raw: OrderedJSON?) -> RepoScriptsStore {
    let v = raw?.object ?? JSONObject()
    func isKey(_ key: String) -> Bool {
      key.jsStarts(with: "/") && key.utf16.count <= maxKey && !key.utf16.contains(0)
    }
    var store = RepoScriptsStore()
    for (key, hashes) in v["approvals"]?.object?.entries ?? [] {
      guard isKey(key), let list = hashes.array else { continue }
      var valid: [String] = []
      for case .string(let h) in list where isHash(h) && !valid.contains(where: { $0.jsEquals(h) }) { valid.append(h) }
      if !valid.isEmpty { store.approvals[key] = .strings(Array(valid.prefix(maxApprovals))) }
    }
    var used = Set<Double>()
    for (key, value) in v["ports"]?.object?.entries ?? [] {
      guard isKey(key), let index = value.number, JSCheck.isInteger(index), index >= 0, !used.contains(index) else {
        continue
      }
      store.ports[key] = .number(index)
      used.insert(index)
    }
    return store
  }

  /// `/^[0-9a-f]{64}$/`.
  static func isHash(_ s: String) -> Bool {
    s.utf16.count == 64 && s.utf16.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }
}
