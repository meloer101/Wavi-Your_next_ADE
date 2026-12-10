// Reading a Claude workflow run from what Claude reports (ultracode, PRD F25, §6.20): stream-json `workflow_progress`
// rows, a task's status word, and the phases a workflow script declares. Port of workflowRows, workflowStatus and
// scriptMeta of src/shared/workflow-run.ts; the snapshot and journal readers are in WorkflowRun.swift. Replayed through
// Vectors/claude-stream.json (the workflow tracker and `workflowCall`) and Vectors/workflows.json.

extension Workflows {
  /// Bounds on what a run holds: a run can have hundreds of agents (2.1.322 caps one workflow at 1000).
  static let maxAgents = 400
  static let maxPhases = 50
  static let labelChars = 120
  static let errorChars = 300

  /// workflow-run.ts's `str`: a non-empty string.
  static func str(_ value: OrderedJSON?) -> String? {
    guard let s = value?.string, !s.isEmpty else { return nil }
    return s
  }

  /// `typeof v === 'number' && Number.isFinite(v)`.
  static func num(_ value: OrderedJSON?) -> Double? {
    guard let n = value?.number, n.isFinite else { return nil }
    return n
  }

  static func phaseIndex(_ phases: inout [WorkflowPhase], _ title: String?) -> Int {
    let name = title ?? ""
    if let at = phases.firstIndex(where: { $0.title == name }) { return at }
    if phases.count >= maxPhases { return phases.count - 1 }
    phases.append(WorkflowPhase(title: name.jsTruncated(labelChars)))
    return phases.count - 1
  }

  /// The phases and agents of `workflow_progress` rows (stream-json and the snapshot share them): `workflow_phase`
  /// `{index, title}`, `workflow_agent` `{index, label, phaseIndex, phaseTitle, agentId, state, model, tokens, queuedAt,
  /// startedAt, durationMs, error, endedWithRun, skipped}`. `state` is `start | progress | done | error`; queued is
  /// `start` without `startedAt`. An agent cut off by a stopped run is `error` with `endedWithRun`: stopped, not failed.
  public static func workflowRows(_ rows: [OrderedJSON], declared: [WorkflowPhase] = []) -> (
    phases: [WorkflowPhase], agents: [WorkflowAgent]
  ) {
    var phases = declared
    var byIndex: [Double: Int] = [:]
    for row in rows {
      guard let row = row.object, row["type"] == .string("workflow_phase") else { continue }
      let at = phaseIndex(&phases, str(row["title"]))
      if let index = num(row["index"]) { byIndex[index] = at }
    }
    var agents: [WorkflowAgent] = []
    for row in rows {
      guard let row = row.object, row["type"] == .string("workflow_agent"), agents.count < maxAgents else { continue }
      let phase: Int
      if let fromIndex = num(row["phaseIndex"]), let known = byIndex[fromIndex] {
        phase = known
      } else {
        phase = phaseIndex(&phases, str(row["phaseTitle"]))
      }
      let started = num(row["startedAt"])
      let raw = str(row["state"])
      let stopped = raw == "error" && (row["endedWithRun"] != nil || row["skipped"] == .bool(true))
      let state: WorkflowAgentState =
        raw == "done" ? .done : stopped ? .stopped : raw == "error" ? .error : started == nil ? .queued : .running
      let error = state == .error ? str(row["error"]) : nil
      agents.append(
        WorkflowAgent(
          id: str(row["agentId"]),
          label: (str(row["label"]) ?? str(row["title"]) ?? "agent \(agents.count + 1)").jsTruncated(labelChars),
          phase: phase, state: state, model: str(row["model"]), startedAt: started, ms: num(row["durationMs"]),
          error: error?.jsTruncated(errorChars)))
    }
    return (phases, agents)
  }

  /// The snapshot's `status` (`completed | failed | killed | paused`, also a live task's `running`).
  public static func workflowStatus(_ raw: OrderedJSON?) -> WorkflowStatus {
    switch raw?.string {
    case "completed": .completed
    case "failed": .failed
    case "killed", "stopped": .stopped
    case "paused": .paused
    default: .running
    }
  }

  static func declaredPhases(_ raw: OrderedJSON?) -> [WorkflowPhase] {
    guard let list = raw?.array else { return [] }
    return list.prefix(maxPhases).compactMap { p in
      guard let p = p.object, let title = str(p["title"]) else { return nil }
      return WorkflowPhase(title: title.jsTruncated(labelChars), detail: str(p["detail"])?.jsTruncated(labelChars))
    }
  }

  /// The phases a workflow script declares (`export const meta = { name, phases: [{ title, detail }] }`, a pure literal
  /// and the script's first statement, as 2.1.322 requires), for the confirmation card before it runs. Phases the
  /// script starts without declaring them appear once it runs. Nil when the meta cannot be read.
  public static func scriptMeta(_ script: String) -> (name: String?, phases: [WorkflowPhase])? {
    let src = Array(script.utf16)
    guard let brace = metaStart(src) else { return nil }
    var reader = LiteralReader(src: src, at: brace)
    guard let value = reader.read(), let meta = value.object else { return nil }
    return (str(meta["name"]).map { $0.jsTruncated(labelChars) }, declaredPhases(meta["phases"]))
  }

  /// Where `/export\s+const\s+meta\s*=\s*\{/` first matches: the index of its `{`.
  private static func metaStart(_ src: [UInt16]) -> Int? {
    func word(_ text: String, at i: Int) -> Int? {
      let units = Array(text.utf16)
      guard i + units.count <= src.count, Array(src[i..<i + units.count]) == units else { return nil }
      return i + units.count
    }
    func spaces(_ i: Int, atLeastOne: Bool) -> Int? {
      var j = i
      while j < src.count, JSText.isWhitespace(src[j]) { j += 1 }
      return atLeastOne && j == i ? nil : j
    }
    for start in src.indices {
      guard var i = word("export", at: start) else { continue }
      guard let a = spaces(i, atLeastOne: true), let b = word("const", at: a), let c = spaces(b, atLeastOne: true),
        let d = word("meta", at: c), let e = word("=", at: spaces(d, atLeastOne: false)!)
      else { continue }
      i = spaces(e, atLeastOne: false)!
      if i < src.count, src[i] == 0x7B { return i }
    }
    return nil
  }
}

/// A JS object / array / string / number / boolean literal (unquoted keys, either quote, trailing commas, comments):
/// workflow-run.ts's `readLiteral`, on UTF-16 units as JavaScript reads the source.
private struct LiteralReader {
  struct Failure: Error {}

  let src: [UInt16]
  var i: Int

  init(src: [UInt16], at: Int) {
    self.src = src
    self.i = at
  }

  mutating func read() -> OrderedJSON? { try? value(0) }

  private func at(_ j: Int) -> UInt16? { j >= 0 && j < src.count ? src[j] : nil }

  private func starts(_ text: String, _ j: Int) -> Bool {
    let units = Array(text.utf16)
    return j + units.count <= src.count && Array(src[j..<j + units.count]) == units
  }

  private func index(of text: String, from j: Int) -> Int? {
    var k = j
    while k < src.count {
      if starts(text, k) { return k }
      k += 1
    }
    return nil
  }

  private mutating func space() {
    while true {
      while i < src.count, JSText.isWhitespace(src[i]) { i += 1 }
      if starts("//", i) {
        i = index(of: "\n", from: i) ?? src.count
      } else if starts("/*", i) {
        i = index(of: "*/", from: i).map { $0 + 2 } ?? src.count
      } else {
        return
      }
    }
  }

  private static let quotes: Set<UInt16> = [0x22, 0x27, 0x60]

  private mutating func string() -> String? {
    guard let quote = at(i), Self.quotes.contains(quote) else { return nil }
    var out: [UInt16] = []
    i += 1
    while i < src.count, src[i] != quote {
      if src[i] == 0x5C, i + 1 < src.count {
        let c = src[i + 1]
        out.append(c == 0x6E ? 0x0A : c == 0x74 ? 0x09 : c)
        i += 2
      } else {
        if quote == 0x60, starts("${", i) { return nil }
        out.append(src[i])
        i += 1
      }
    }
    if i >= src.count { return nil }
    i += 1
    return JSText.string(out)
  }

  /// `/^[A-Za-z_$][\w$]*/` on the next 64 units.
  private func identifier() -> String? {
    let end = Swift.min(src.count, i + 64)
    func isStart(_ u: UInt16) -> Bool {
      (0x41...0x5A).contains(u) || (0x61...0x7A).contains(u) || u == 0x5F || u == 0x24
    }
    guard i < end, isStart(src[i]) else { return nil }
    var j = i + 1
    while j < end, isStart(src[j]) || JSCheck.isDigit(src[j]) { j += 1 }
    return JSText.string(src[i..<j])
  }

  /// `/^(true|false|null|-?\d+(?:\.\d+)?)/` on the next 32 units.
  private func word() -> String? {
    let end = Swift.min(src.count, i + 32)
    let window = Array(src[Swift.min(i, end)..<end])
    for literal in ["true", "false", "null"] where window.starts(with: literal.utf16) { return literal }
    var j = 0
    if j < window.count, window[j] == 0x2D { j += 1 }
    let digitsFrom = j
    while j < window.count, JSCheck.isDigit(window[j]) { j += 1 }
    guard j > digitsFrom else { return nil }
    if j + 1 < window.count, window[j] == 0x2E, JSCheck.isDigit(window[j + 1]) {
      j += 1
      while j < window.count, JSCheck.isDigit(window[j]) { j += 1 }
    }
    return JSText.string(window[..<j])
  }

  private mutating func value(_ depth: Int) throws -> OrderedJSON {
    if depth > 8 { throw Failure() }
    space()
    let c = at(i)
    if c == 0x7B {
      i += 1
      var object = JSONObject()
      while true {
        space()
        if at(i) == 0x7D {
          i += 1
          return .object(object)
        }
        let quoted = at(i) == 0x22 || at(i) == 0x27
        guard let key = quoted ? string() : identifier() else { throw Failure() }
        if !(at(i - 1) == 0x22 || at(i - 1) == 0x27) { i += key.utf16.count }
        space()
        guard at(i) == 0x3A else { throw Failure() }
        i += 1
        object[key] = try value(depth + 1)
        space()
        if at(i) == 0x2C {
          i += 1
        } else if at(i) != 0x7D {
          throw Failure()
        }
      }
    }
    if c == 0x5B {
      i += 1
      var items: [OrderedJSON] = []
      while true {
        space()
        if at(i) == 0x5D {
          i += 1
          return .array(items)
        }
        items.append(try value(depth + 1))
        space()
        if at(i) == 0x2C {
          i += 1
        } else if at(i) != 0x5D {
          throw Failure()
        }
      }
    }
    if let c, Self.quotes.contains(c) {
      guard let s = string() else { throw Failure() }
      return .string(s)
    }
    guard let word = word() else { throw Failure() }
    i += word.utf16.count
    switch word {
    case "true": return .bool(true)
    case "false": return .bool(false)
    case "null": return .null
    default: return .number(Double(word) ?? .nan)
    }
  }
}
