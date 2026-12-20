// How the conversation is laid out (Figma 62E, 122′): the thinking and tool calls between two of the agent's texts are
// one summary line that says what they did, a finished turn that changed files ends with its totals, and an answered
// prompt leaves a line where it was answered.
// Done on the phone from the transcript items, so the Mac's parser (src/shared/transcript-chat.ts) does not change.
// Pure; WaviTests/TranscriptGroupsTests.swift.
import Foundation

/// A permission or question answered while the phone watched: where (this phone, or the Mac) and what.
struct Receipt: Equatable, Sendable, Identifiable {
  let id: String
  let at: Double
  let onPhone: Bool
  let text: String
}

/// The thinking and tool calls between two of the agent's texts, drawn as one summary row (PRD v1.266). `items` are
/// `thinking` and `tool`, in order.
struct StepRun: Equatable, Sendable {
  let id: String
  let items: [ChatItem]
  // Read on every frame of a swept row: worked out once.
  let calls: [ChatItem]
  let running: Bool
  let failed: Int
  let added: Int
  let removed: Int

  init(id: String, items: [ChatItem]) {
    self.id = id
    self.items = items
    let calls = items.filter { $0.kind == "tool" }
    self.calls = calls
    running = calls.contains { $0.state == "running" }
    failed = calls.filter { $0.state == "error" }.count
    let changes = calls.flatMap(\.changes)
    added = changes.reduce(0) { $0 + $1.added }
    removed = changes.reduce(0) { $0 + $1.removed }
  }

  /// A thought that is the whole run: opened, it is its text, not a row the summary already is.
  var loneThought: ChatItem? { items.count == 1 && calls.isEmpty ? items[0] : nil }
  /// The call a tap on the summary goes straight to: the run is that one call, with no thought to read beside it.
  var onlyCall: ChatItem? { calls.count == 1 && !items.contains(where: \.hasThought) ? calls[0] : nil }
  /// Whether opening it shows anything: calls, or a thought with words.
  var openable: Bool { !calls.isEmpty || items.contains(where: \.hasThought) }
}

extension ChatItem {
  /// A thought with words to open.
  var hasThought: Bool { kind == "thinking" && !(text ?? "").isEmpty }
}

/// Milliseconds as whole seconds, safe to convert for any number a transcript can hold.
func wholeSeconds(_ ms: Double) -> Int {
  guard ms.isFinite else { return 0 }
  return Int(min(max(ms / 1000, 0), 1e9).rounded())
}

/// What a finished turn changed: files, lines, and the tool calls with the diffs.
struct TurnChange: Equatable, Sendable {
  let id: String
  let files: Int
  let added: Int
  let removed: Int
  let tools: [String]
  /// The finished turn's answer, when it has one: its time and copy go under the totals (Figma 104B1).
  var reply: ChatItem? = nil
}

/// A finished turn's process (thinking, tools, intermediate text, answers given) folded into one line, 「工作了 1 分 15 秒」.
/// `entries` are `.item`, `.steps` and `.receipt`, in order.
struct TurnFold: Equatable, Sendable {
  let id: String
  /// From the user's message to the final reply (or, with none, to the turn's last entry).
  let ms: Double
  let entries: [TranscriptBlock]
}

enum TranscriptBlock: Equatable, Sendable, Identifiable {
  case item(ChatItem)
  case steps(StepRun)
  case turn(TurnChange)
  case receipt(Receipt)
  case fold(TurnFold)
  /// A finished turn's final reply. `meta`: its time and copy go under it (off when the turn's totals carry them).
  case reply(ChatItem, meta: Bool)

  var id: String {
    switch self {
    case .item(let item): item.id
    case .steps(let run): run.id
    case .turn(let turn): turn.id
    case .receipt(let receipt): receipt.id
    case .fold(let fold): fold.id
    case .reply(let item, _): item.id
    }
  }
}

private let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
/// Calls that keep a row of their own and split a run: a subagent's, and a question or plan the agent asks (the
/// desktop's `isSubagentTool` and `ASKS_YOU`).
private let apartTools: Set<String> = ["Agent", "Task", "Subagent", "AskUserQuestion", "ExitPlanMode"]
/// A task list can come after the call that asks (the desktop's `waitingToolId` passes over it).
private let todoTools: Set<String> = ["TodoWrite", "Plan"]

/// The call a pending permission belongs to, as the desktop finds it: the last call, while it still runs and a
/// permission is asked for.
func waitingToolId(_ items: [ChatItem], prompts: [RemotePrompt]) -> String? {
  guard prompts.contains(where: { $0.kind == "permission" }) else { return nil }
  let last = items.last { $0.kind == "tool" && !todoTools.contains($0.name ?? "") }
  return last?.state == "running" ? last?.id : nil
}

/// The call the run row names now, as the desktop's `runRowOf` finds it: the feed ends with it, running. Nil when the
/// run row says 思考中 (no `action`) or there is none.
func runRowCall(_ items: [ChatItem], running: Bool, action: String?) -> String? {
  guard running, action != nil, let last = items.last(where: { $0.parent == nil }), last.kind == "tool", last.state == "running",
    !apartTools.contains(last.name ?? "")
  else { return nil }
  return last.id
}

/// Thinking and calls in a row become one `.steps`; everything else stays as it is and splits them.
private func groupSteps(_ entries: [TranscriptBlock], waiting: String?) -> [TranscriptBlock] {
  var out: [TranscriptBlock] = []
  var run: [ChatItem] = []
  func flush() {
    if let first = run.first { out.append(.steps(StepRun(id: "run-\(first.id)", items: run))) }
    run = []
  }
  for entry in entries {
    if case .item(let item) = entry,
      item.kind == "thinking" || (item.kind == "tool" && !apartTools.contains(item.name ?? "") && item.id != waiting) {
      run.append(item)
    } else {
      flush()
      out.append(entry)
    }
  }
  flush()
  return out
}

/// A call as 「动词 目标」.
struct ToolPhrase: Equatable, Sendable {
  let verb: String
  let target: String
}

/// What a summary row says.
struct StepSummary: Equatable, Sendable {
  enum Head: Equatable, Sendable {
    /// The kinds of two or more calls, or 「思考了 3s」.
    case words(String)
    /// Exactly one call.
    case call(ToolPhrase)
  }
  let head: Head
  /// The call running now, after the words of two or more, unless the run row already names it. A single running call is
  /// the head itself.
  let live: ToolPhrase?
  /// 「N 个失败」.
  let failed: String?
}

/// The words of the tool rows: the desktop's table in the app's language. Without a table (an older Shared.json) a tool
/// shows its own name and counts are plain numbers.
struct ToolText: Sendable {
  let words: Shared.ToolWords?
  let language: AppLanguage

  static var current: ToolText { ToolText(words: Shared.data.toolWords, language: .current) }

  private var table: Shared.ToolWords.Language? { language == .zh ? words?.zh : words?.en }

  func icon(_ name: String) -> String { words?.icons[name] ?? "wrench" }

  func phrase(_ call: ChatItem) -> ToolPhrase {
    let name = call.name ?? ""
    return ToolPhrase(verb: table?.verbs[name] ?? name, target: call.arg ?? "")
  }

  /// 「思考了 3s」, 「思考了 1m 5s」, 「思考了」 without a duration.
  func thought(_ ms: Double?) -> String {
    guard let ms, ms.isFinite, ms >= 0 else { return table?.thought ?? "…" }
    let seconds = max(1, wholeSeconds(ms))
    let time = seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    return table?.thoughtFor.replacingOccurrences(of: "{time}", with: time) ?? time
  }

  func failed(_ count: Int) -> String? {
    guard count > 0 else { return nil }
    return table?.failed.replacingOccurrences(of: "{n}", with: "\(count)") ?? "✕ \(count)"
  }

  /// 「读取了 2 个文件，运行了 1 条命令」: each kind once, in the order it first came.
  func group(_ calls: [ChatItem]) -> String {
    var order: [String] = []
    var kinds: [String: (name: String, kind: Shared.ToolWords.Kind?, calls: [ChatItem])] = [:]
    for call in calls {
      let name = call.name ?? ""
      let kind = words?.kinds[name]
      let key = kind?.kind ?? "other:\(name)"
      if kinds[key] == nil {
        order.append(key)
        kinds[key] = (name, kind, [])
      }
      kinds[key]?.calls.append(call)
    }
    return order.compactMap { kinds[$0] }.map { entry in
      let distinct = entry.kind?.distinct == true
      let targets = entry.calls.flatMap { call in call.changes.isEmpty ? [call.arg ?? ""] : call.changes.map(\.path) }
      let count = distinct ? Set(targets).count : entry.calls.count
      var template = count == 1 ? table?.otherToolOne : nil
      if let kind = entry.kind?.kind {
        if kind == "skill", count == 1, let arg = entry.calls.first?.arg, !arg.isEmpty {
          return table?.skillOne.replacingOccurrences(of: "{arg}", with: arg) ?? "\(entry.name) \(arg)"
        }
        template = (count == 1 ? table?.groupOne?[kind] : nil) ?? table?.group[kind]
      } else {
        template = template ?? table?.otherTool
      }
      return (template ?? "{name} {n}")
        .replacingOccurrences(of: "{n}", with: "\(count)")
        .replacingOccurrences(of: "{name}", with: entry.name)
    }.joined(separator: table?.separator ?? " · ")
  }

  /// `runCall`: the call the run row names (`runRowCall`); it is not said a second time after the words.
  func summary(_ run: StepRun, runCall: String? = nil) -> StepSummary {
    let calls = run.calls
    let failed = failed(run.failed)
    if calls.isEmpty {
      let durations = run.items.compactMap(\.ms)
      return StepSummary(head: .words(thought(durations.isEmpty ? nil : durations.reduce(0, +))), live: nil, failed: failed)
    }
    if calls.count == 1 { return StepSummary(head: .call(phrase(calls[0])), live: nil, failed: failed) }
    return StepSummary(head: .words(group(calls)), live: calls.last { $0.state == "running" && $0.id != runCall }.map(phrase), failed: failed)
  }
}

/// The line left after an answer (Figma 59 Mobile/Receipt).
func receiptText(_ prompt: RemotePrompt, decision: String?, onPhone: Bool) -> String {
  let subject = prompt.kind == "permission" ? (prompt.summary ?? "") : (prompt.questions?.first?.question ?? "")
  // Whole phrases: the word order differs between languages.
  if prompt.kind != "permission" {
    if onPhone && decision == "skip" { return String(localized: "在这台手机上跳过 · \(subject)") }
    return onPhone ? String(localized: "在这台手机上回答 · \(subject)") : String(localized: "在 Mac 上回答 · \(subject)")
  }
  if !onPhone { return String(localized: "在 Mac 上处理 · \(subject)") }
  switch decision {
  case "deny": return String(localized: "在这台手机上拒绝 · \(subject)")
  case "allow-always": return String(localized: "在这台手机上总是允许 · \(subject)")
  default: return String(localized: "在这台手机上允许 · \(subject)")
  }
}

/// The item kinds `FeedRow` draws.
private let shownKinds: Set<String> = ["user", "text", "thinking", "tool", "system"]

/// `turnOpen`: the agent is still at the last turn (no totals for it yet). `waiting`: the call a permission is asked
/// for, which keeps its own row.
func transcriptBlocks(_ items: [ChatItem], receipts: [Receipt], turnOpen: Bool, waiting: String? = nil) -> [TranscriptBlock] {
  // Answers go after the last item or answer that came before them.
  // A line of a type the Mac does not know (`unknown`, or a kind newer than this app) has nothing to show: it is left out
  // rather than drawn as a placeholder row.
  var entries: [TranscriptBlock] = items.filter { shownKinds.contains($0.kind) }.map { .item($0) }
  for receipt in receipts.sorted(by: { $0.at < $1.at }) {
    let index = entries.lastIndex {
      switch $0 {
      case .item(let item): item.at <= receipt.at
      case .receipt(let earlier): earlier.at <= receipt.at
      default: false
      }
    }.map { $0 + 1 } ?? 0
    entries.insert(.receipt(receipt), at: index)
  }
  // Turns start at each message of the user's.
  var turns: [[TranscriptBlock]] = [[]]
  for entry in entries {
    if case .item(let item) = entry, item.kind == "user", !(turns.last?.isEmpty ?? true) { turns.append([]) }
    turns[turns.count - 1].append(entry)
  }
  var out: [TranscriptBlock] = []
  for (index, turn) in turns.enumerated() {
    let edits = turn.compactMap { entry -> ChatItem? in
      if case .item(let item) = entry, item.kind == "tool", editTools.contains(item.name ?? ""), item.diff != nil { return item }
      return nil
    }
    let finished = index < turns.count - 1 || !turnOpen
    let totals = finished && !edits.isEmpty
    // A subagent's own items are not drawn; the turn's totals still count what it changed.
    let drawn = turn.filter { if case .item(let item) = $0 { item.parent == nil } else { true } }
    if finished, let folded = foldedTurn(drawn, totals: totals, waiting: waiting) {
      out.append(contentsOf: folded.blocks)
      if totals, case .item(let first) = turn.first { out.append(turnTotals(first, edits, reply: folded.answer)) }
      continue
    }
    out.append(contentsOf: groupSteps(drawn, waiting: waiting))
    if totals, case .item(let first) = turn.first { out.append(turnTotals(first, edits)) }
  }
  return out
}

private func turnTotals(_ first: ChatItem, _ edits: [ChatItem], reply: ChatItem? = nil) -> TranscriptBlock {
  let diffs = edits.compactMap(\.diff)
  return .turn(TurnChange(id: "turn-\(first.id)", files: Set(diffs.map(\.path)).count, added: diffs.reduce(0) { $0 + $1.added },
    removed: diffs.reduce(0) { $0 + $1.removed }, tools: edits.map(\.id), reply: reply))
}

private func entryAt(_ entry: TranscriptBlock) -> Double {
  switch entry {
  case .item(let item): item.at
  case .receipt(let receipt): receipt.at
  default: 0
  }
}

/// A finished turn as: the user's message (if it has one), the fold of everything before the answer, the answer. The
/// answer is the last text once trailing receipts and system lines are skipped (they go into the fold); a trailing tool or
/// thinking means no answer. A turn that is only an answer has no fold, and one with no agent item at all (only receipts)
/// keeps its entries as they were. Nil when the turn has no agent entry.
private func foldedTurn(_ turn: [TranscriptBlock], totals: Bool, waiting: String?) -> (blocks: [TranscriptBlock], answer: ChatItem?)? {
  var head: [TranscriptBlock] = []
  var agent = turn
  if case .item(let first) = turn.first, first.kind == "user" {
    head = [turn[0]]
    agent = Array(turn.dropFirst())
  }
  guard !agent.isEmpty else { return nil }
  var answerIndex: Int?
  scan: for index in agent.indices.reversed() {
    guard case .item(let item) = agent[index] else { continue }
    if item.kind == "system" { continue }
    if item.kind == "text" { answerIndex = index }
    break scan
  }
  var answer: ChatItem?
  if let answerIndex, case .item(let item) = agent[answerIndex] { answer = item }
  var process = agent
  if let answerIndex { process.remove(at: answerIndex) }
  var out = head
  guard process.contains(where: { if case .item = $0 { true } else { false } }) else {
    // Nothing to fold: receipts only.
    for (index, entry) in agent.enumerated() {
      if index == answerIndex, let answer { out.append(.reply(answer, meta: !totals)) } else { out.append(entry) }
    }
    return (out, answer)
  }
  let start = (head.first.map(entryAt)) ?? entryAt(agent[0])
  let end = answer?.at ?? entryAt(agent[agent.count - 1])
  if let first = process.first {
    out.append(.fold(TurnFold(id: "fold-\(first.id)", ms: max(0, end - start), entries: groupSteps(process, waiting: waiting))))
  }
  if let answer { out.append(.reply(answer, meta: !totals)) }
  return (out, answer)
}

/// 工作了 N 秒 / N 分 M 秒 / N 小时 M 分.
func workedFor(_ ms: Double) -> String {
  let seconds = wholeSeconds(ms)
  if seconds < 60 { return String(localized: "工作了 \(seconds) 秒") }
  if seconds < 3600 { return String(localized: "工作了 \(seconds / 60) 分 \(seconds % 60) 秒") }
  return String(localized: "工作了 \(seconds / 3600) 小时 \(seconds % 3600 / 60) 分")
}

/// The time under a message: 19:41 on the same day as `now`, month, day and time on an earlier one.
func messageTime(_ at: Double, now: Double, calendar: Calendar = .current, locale: Locale = .current) -> String {
  let date = Date(timeIntervalSince1970: at / 1000)
  let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
  if calendar.isDate(date, inSameDayAs: Date(timeIntervalSince1970: now / 1000)) { return date.formatted(style.hour().minute()) }
  return date.formatted(style.month(.abbreviated).day().hour().minute())
}

// MARK: - 任务清单 (Figma C1)

/// The agent's task list as its last task-list call left it, while something on it is not done; nil otherwise (no list
/// in the loaded feed, or every item completed).
func openTodos(_ items: [ChatItem]) -> [ChatTodo]? {
  guard let list = items.last(where: { $0.todos != nil })?.todos, !list.isEmpty,
    list.contains(where: { $0.status != "completed" })
  else { return nil }
  return list
}

/// `2/5` and the item the agent is on (else the first not started).
func todoSummary(_ list: [ChatTodo]) -> (done: Int, total: Int, current: String) {
  let done = list.filter { $0.status == "completed" }.count
  let current = list.first { $0.status == "in_progress" } ?? list.first { $0.status != "completed" }
  return (done, list.count, current?.text ?? "")
}
