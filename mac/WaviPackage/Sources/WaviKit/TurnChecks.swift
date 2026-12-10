// “这一轮跑过哪些检查” (PRD F9 / F4): the tests, lint, typecheck and builds an agent ran since the user's last prompt,
// and how each came out, so “做完了” can be checked against what actually passed. Port of src/shared/turn-checks.ts;
// Tests/WaviKitTests/Vectors/turn-checks.json holds its outputs in both languages. Pure: the hooks side keeps one
// TurnChecks per session (CheckCommands reads each Bash call), the interface only shows it.
//
// The JSON form (`json`, `init?(json:)`) is the TS object as `JSON.stringify` writes it, keys in the order the TS builds
// them: since, edited, runs, known, previous; each run kind, command, outcome, basis, full, at.
import Foundation

public enum CheckKind: String, CaseIterable, Hashable, Sendable {
  case test, lint, typecheck, build

  /// `KIND_ORDER`: test · lint · typecheck · build.
  public static let order: [CheckKind] = allCases

  /// Kinds that “未跑” is said for; a build is not expected every turn.
  static let expected: Set<CheckKind> = [.test, .lint, .typecheck]

  /// `KIND_LABEL`: the short label of the checks line (`测试 ✓ · lint ✗`).
  public func label(_ lang: Lang) -> String {
    switch self {
    case .test: checksString("turnChecks.label.test", "测试", lang)
    case .lint: checksString("turnChecks.label.lint", "lint", lang)
    case .typecheck: checksString("turnChecks.label.typecheck", "类型", lang)
    case .build: checksString("turnChecks.label.build", "构建", lang)
    }
  }

  /// The kind in a sentence: “类型检查没过”.
  func name(_ lang: Lang) -> String {
    switch self {
    case .test: checksString("turnChecks.name.test", "测试", lang)
    case .lint: checksString("turnChecks.name.lint", "lint", lang)
    case .typecheck: checksString("turnChecks.name.typecheck", "类型检查", lang)
    case .build: checksString("turnChecks.name.build", "构建", lang)
    }
  }
}

/// `unknown`: it ran, but neither an exit code nor the runner's summary says how it ended.
public enum CheckOutcome: String, Hashable, Sendable {
  case pass, fail, unknown
}

/// Where an outcome came from: the exit code, the runner's summary line (no exit code: Codex, a pipe), or nothing.
public enum CheckBasis: String, Hashable, Sendable {
  case exit, output, none
}

public struct CheckRun: Hashable, Sendable {
  public var kind: CheckKind
  /// The command as run (one simple command, no env or redirections, ≤ 120 units); with `kind`, the check's identity.
  public var command: String
  public var outcome: CheckOutcome
  public var basis: CheckBasis
  /// Not narrowed to some files or tests: a full run that passes settles earlier failures of its kind.
  public var full: Bool
  /// Epoch ms of the PostToolUse.
  public var at: Double

  public init(kind: CheckKind, command: String, outcome: CheckOutcome, basis: CheckBasis, full: Bool, at: Double) {
    self.kind = kind
    self.command = command
    self.outcome = outcome
    self.basis = basis
    self.full = full
    self.at = at
  }

  /// `runNote`: how the outcome is known when it is not from the exit code.
  public func note(_ lang: Lang) -> String? {
    if basis == .output { return checksString("turnChecks.byOutput", "按输出判断", lang) }
    return outcome == .unknown ? checksString("turnChecks.unclear", "看不出结果", lang) : nil
  }

  public var json: OrderedJSON {
    .object(
      JSONObject([
        ("kind", .string(kind.rawValue)), ("command", .string(command)), ("outcome", .string(outcome.rawValue)),
        ("basis", .string(basis.rawValue)), ("full", .bool(full)), ("at", .number(at)),
      ]))
  }

  public init?(json: OrderedJSON) {
    guard let o = json.object, let kind = o["kind"]?.string.flatMap(CheckKind.init(rawValue:)),
      let command = o["command"]?.string, let outcome = o["outcome"]?.string.flatMap(CheckOutcome.init(rawValue:)),
      let basis = o["basis"]?.string.flatMap(CheckBasis.init(rawValue:)), let full = o["full"]?.bool,
      let at = o["at"]?.number
    else { return nil }
    self.init(kind: kind, command: command, outcome: outcome, basis: basis, full: full, at: at)
  }
}

/// One turn's record: what ran and whether the agent changed files.
public struct TurnRecord: Hashable, Sendable {
  /// Epoch ms of the UserPromptSubmit that began the turn (0: before the first one Wavi saw).
  public var since: Double
  /// The agent edited files (Edit / Write / MultiEdit / NotebookEdit, Codex apply_patch). Bash edits are not seen.
  public var edited: Bool
  /// Latest run of each distinct check, oldest first.
  public var runs: [CheckRun]

  public init(since: Double, edited: Bool, runs: [CheckRun]) {
    self.since = since
    self.edited = edited
    self.runs = runs
  }

  var touched: Bool { edited || !runs.isEmpty }

  public var json: OrderedJSON {
    .object(JSONObject([("since", .number(since)), ("edited", .bool(edited)), ("runs", .array(runs.map(\.json)))]))
  }

  public init?(json: OrderedJSON) {
    guard let o = json.object, let since = o["since"]?.number, let edited = o["edited"]?.bool,
      let list = o["runs"]?.array
    else { return nil }
    let runs = list.compactMap(CheckRun.init(json:))
    guard runs.count == list.count else { return nil }
    self.init(since: since, edited: edited, runs: runs)
  }
}

public struct TurnChecks: Hashable, Sendable {
  public var since: Double
  public var edited: Bool
  public var runs: [CheckRun]
  /// Kinds this session ran in earlier turns: the ones this turn not running is worth saying (“类型 未跑”).
  public var known: [CheckKind]
  /// The last turn that edited or checked, while this one has done neither (“提交一下”, a question): its results still
  /// describe the code, so they are shown as 上一轮.
  public var previous: TurnRecord?

  /// Keeps a runaway turn (a loop of one-file test runs) from flooding the interface.
  public static let maxRuns = 24

  public init(since: Double, edited: Bool, runs: [CheckRun], known: [CheckKind], previous: TurnRecord? = nil) {
    self.since = since
    self.edited = edited
    self.runs = runs
    self.known = known
    self.previous = previous
  }

  /// `emptyTurnChecks()`.
  public static let empty = TurnChecks(since: 0, edited: false, runs: [], known: [])

  var record: TurnRecord { TurnRecord(since: since, edited: edited, runs: runs) }

  /// A new prompt: a fresh turn. What the last one ran becomes known, and it is kept as 上一轮 if it did anything.
  public func beginTurn(at: Double) -> TurnChecks {
    let known = CheckKind.order.filter { k in self.known.contains(k) || runs.contains { $0.kind == k } }
    return TurnChecks(since: at, edited: false, runs: [], known: known, previous: record.touched ? record : previous)
  }

  /// `recordEdit`: the agent changed files, so earlier results no longer describe the code.
  public func recordEdit() -> TurnChecks {
    if edited && previous == nil { return self }
    var out = self
    out.previous = nil
    out.edited = true
    return out
  }

  /// New runs replace the earlier run of the same check (kind + command); the oldest fall off past `maxRuns`.
  public func recordRuns(_ new: [CheckRun]) -> TurnChecks {
    if new.isEmpty { return self }
    var list = runs
    for run in new {
      list = list.filter { $0.kind != run.kind || !$0.command.utf16.elementsEqual(run.command.utf16) } + [run]
    }
    var out = self
    out.previous = nil
    out.runs = Array(list.suffix(Self.maxRuns))
    return out
  }

  /// `turnCheckView`: what to show, or nil when there is nothing to say (no edits and no checks, this turn or before).
  public var view: TurnCheckView? {
    let current = record.touched
    guard let shown = current ? record : previous else { return nil }
    var kinds: [KindSummary] = []
    for kind in CheckKind.order {
      let runs = shown.runs.filter { $0.kind == kind }
      if !runs.isEmpty {
        kinds.append(KindSummary(kind: kind, status: KindStatus(TurnCheckView.kindStatus(runs))))
      } else if CheckKind.expected.contains(kind) && known.contains(kind) {
        kinds.append(KindSummary(kind: kind, status: .notRun))
      }
    }
    return TurnCheckView(turn: current ? .current : .previous, edited: shown.edited, kinds: kinds, runs: shown.runs)
  }

  /// `sameTurnChecks`: the same JSON text, as the TS compares them.
  public static func same(_ a: TurnChecks, _ b: TurnChecks) -> Bool { a.json.stringify() == b.json.stringify() }

  public var json: OrderedJSON {
    var o = JSONObject([
      ("since", .number(since)), ("edited", .bool(edited)), ("runs", .array(runs.map(\.json))),
      ("known", .strings(known.map(\.rawValue))),
    ])
    if let previous { o["previous"] = previous.json }
    return .object(o)
  }

  /// The JSON value of `json`, for `AgentEvent.checks` while that still carries a JSONValue.
  public var jsonValue: JSONValue { Self.value(json) }

  /// The TS object back; nil when a field is missing or of the wrong type (an absent `previous` is none).
  public init?(json: OrderedJSON) {
    guard let record = TurnRecord(json: json), let list = json["known"]?.array else { return nil }
    let known = list.compactMap { $0.string.flatMap(CheckKind.init(rawValue:)) }
    guard known.count == list.count else { return nil }
    var previous: TurnRecord?
    if let p = json["previous"] {
      guard let parsed = TurnRecord(json: p) else { return nil }
      previous = parsed
    }
    self.init(since: record.since, edited: record.edited, runs: record.runs, known: known, previous: previous)
  }

  public init?(json: JSONValue) { self.init(json: Self.ordered(json)) }

  private static func value(_ json: OrderedJSON) -> JSONValue {
    switch json {
    case .null: .null
    case .bool(let b): .bool(b)
    case .number(let n): .number(n)
    case .string(let s): .string(s)
    case .array(let a): .array(a.map(value))
    case .object(let o): .object(Dictionary(o.entries.map { ($0.key, value($0.value)) }, uniquingKeysWith: { $1 }))
    }
  }

  private static func ordered(_ json: JSONValue) -> OrderedJSON {
    switch json {
    case .null: .null
    case .bool(let b): .bool(b)
    case .number(let n): .number(n)
    case .string(let s): .string(s)
    case .array(let a): .array(a.map(ordered))
    case .object(let o): .object(JSONObject(o.map { ($0.key, ordered($0.value)) }))
    }
  }
}

public enum KindStatus: String, Hashable, Sendable {
  case pass, fail, unknown
  case notRun = "not-run"

  init(_ outcome: CheckOutcome) {
    switch outcome {
    case .pass: self = .pass
    case .fail: self = .fail
    case .unknown: self = .unknown
    }
  }

  var mark: String? {
    switch self {
    case .pass: "✓"
    case .fail: "✗"
    case .unknown: "?"
    case .notRun: nil
    }
  }

  func said(_ lang: Lang) -> String {
    switch self {
    case .pass: checksString("turnChecks.said.pass", "通过", lang)
    case .fail: checksString("turnChecks.said.fail", "没过", lang)
    case .unknown: checksString("turnChecks.said.unknown", "结果不明", lang)
    case .notRun: checksString("turnChecks.said.notRun", "没跑", lang)
    }
  }
}

public struct KindSummary: Hashable, Sendable {
  public var kind: CheckKind
  public var status: KindStatus
}

public enum ChecksTone: String, Hashable, Sendable {
  case ok, warn, error
}

public struct TurnCheckView: Hashable, Sendable {
  public enum Turn: String, Hashable, Sendable {
    /// previous: this turn has neither edited nor checked, so the last turn that did is shown.
    case current, previous
  }

  public var turn: Turn
  public var edited: Bool
  public var kinds: [KindSummary]
  public var runs: [CheckRun]

  /// How a kind came out: a full run that passed settles every earlier run of its kind; of the rest, any failure fails
  /// it, then any unknown leaves it unknown.
  public static func kindStatus(_ runs: [CheckRun]) -> CheckOutcome {
    let settledAt = runs.filter { $0.full && $0.outcome == .pass }.map(\.at).reduce(-1, Swift.max)
    let live = runs.filter { $0.at >= settledAt }
    if live.contains(where: { $0.outcome == .fail }) { return .fail }
    if live.contains(where: { $0.outcome == .unknown }) { return .unknown }
    return .pass
  }

  private func when(_ lang: Lang) -> String {
    turn == .current
      ? checksString("turnChecks.current", "这一轮", lang) : checksString("turnChecks.previous", "上一轮", lang)
  }

  /// `checksText`: `测试 ✓ · lint ✗ · 类型 未跑`; `没跑检查` when the turn edited files and ran none.
  public func text(_ lang: Lang) -> String {
    if kinds.isEmpty { return checksString("turnChecks.noChecks", "没跑检查", lang) }
    return kinds.map { k in
      "\(k.kind.label(lang)) \(k.status.mark ?? checksString("turnChecks.notRunMark", "未跑", lang))"
    }.joined(separator: " · ")
  }

  /// `checksDescription`, the accessible name / tooltip: `这一轮：测试通过，lint 没过，类型检查没跑`.
  public func description(_ lang: Lang) -> String {
    let when = when(lang)
    if kinds.isEmpty { return checksString("turnChecks.editedNoChecks", "\(when)改了文件，没跑检查", lang) }
    let start =
      turn == .current
      ? checksString("turnChecks.currentStart", "这一轮", lang)
      : checksString("turnChecks.previousStart", "上一轮", lang)
    let items = kinds.map { k in
      checksString("turnChecks.kindSaid", "\(k.kind.name(lang))\(k.status.said(lang))", lang)
    }.joined(separator: checksString("turnChecks.itemsSep", "，", lang))
    return spaced(checksString("turnChecks.description", "\(start)：\(items)", lang))
  }

  /// `checksVerdict`: the merge sheet's line (PRD F4), its tone and sentence; never a reason not to merge.
  public func verdict(agent: String, _ lang: Lang) -> (tone: ChecksTone, text: String) {
    let (tone, line) = rawVerdict(agent: agent, lang)
    return (tone, spaced(line))
  }

  private func rawVerdict(agent: String, _ lang: Lang) -> (ChecksTone, String) {
    let when = when(lang)
    func names(_ status: KindStatus) -> String {
      kinds.filter { $0.status == status }.map { $0.kind.name(lang) }
        .joined(separator: checksString("turnChecks.namesSep", "、", lang))
    }
    if kinds.isEmpty {
      return (.warn, checksString("turnChecks.agentEditedNoChecks", "\(agent) \(when)改了文件，没跑检查", lang))
    }
    let failed = names(.fail)
    if !failed.isEmpty { return (.error, checksString("turnChecks.agentFailed", "\(agent) \(when)的\(failed)没过", lang)) }
    let unknown = names(.unknown)
    if !unknown.isEmpty {
      return (.warn, checksString("turnChecks.agentUnknown", "\(agent) \(when)跑了\(unknown)，看不出结果", lang))
    }
    let missing = names(.notRun)
    if !missing.isEmpty {
      return (.warn, checksString("turnChecks.agentMissing", "\(agent) \(when)没跑\(missing)", lang))
    }
    return (.ok, checksString("turnChecks.agentPassed", "\(agent) \(when)跑过的检查都通过了", lang))
  }
}

/// A `turnChecks.*` catalog entry. The keys are symbolic because the short words collide with other modules' keys and
/// with each other (测试 is “Tests” as a label and “tests” in a sentence; 这一轮 starts a sentence or sits inside one).
func checksString(_ key: StaticString, _ value: String.LocalizationValue, _ lang: Lang) -> String {
  String(
    localized: LocalizedStringResource(
      key, defaultValue: value, locale: lang.locale, bundle: .atURL(Bundle.module.bundleURL)))
}

/// A space where Latin meets CJK (“lint 没过”, “的 lint”), as the rest of the UI copy writes it: the TS's
/// `/([A-Za-z0-9])(?=[一-鿿])/g` then `/([一-鿿])(?=[A-Za-z])/g`, over UTF-16 units.
func spaced(_ text: String) -> String {
  func pass(_ units: [UInt16], _ before: (UInt16) -> Bool, _ after: (UInt16) -> Bool) -> [UInt16] {
    var out: [UInt16] = []
    for (i, unit) in units.enumerated() {
      out.append(unit)
      if before(unit) && i + 1 < units.count && after(units[i + 1]) { out.append(0x20) }
    }
    return out
  }
  let cjk = { (u: UInt16) in (0x4E00...0x9FFF).contains(u) }
  let letter = { (u: UInt16) in (0x41...0x5A).contains(u) || (0x61...0x7A).contains(u) }
  return JSText.string(pass(pass(Array(text.utf16), JSCheck.isAlnum, cjk), cjk, letter))
}
