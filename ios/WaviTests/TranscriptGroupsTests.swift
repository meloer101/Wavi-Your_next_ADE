// TranscriptGroups.swift: the thinking and calls between two of the agent's texts are one summary line (PRD v1.266), a
// finished turn that changed files ends with its totals, answers are left where they happened (Figma 62E, 122′).
import Foundation
import Testing
@testable import Wavi

private func user(_ id: String, at: Double) -> ChatItem { ChatItem(kind: "user", id: id, at: at, text: "go") }
private func text(_ id: String, at: Double) -> ChatItem { ChatItem(kind: "text", id: id, at: at, text: "done") }
private func tool(_ id: String, _ name: String, _ arg: String, at: Double, state: String = "ok", added: Int = 0, removed: Int = 0) -> ChatItem {
  let diff = added + removed > 0 ? ToolDiff(path: arg, hunks: [], added: added, removed: removed, truncated: false) : nil
  return ChatItem(kind: "tool", id: id, at: at, name: name, arg: arg, state: state, diff: diff)
}

@Suite struct TranscriptGroupsTests {
  @Test func itemsOfAKindThePhoneDoesNotDrawAreLeftOut() {
    let items = [user("u", at: 1), ChatItem(kind: "unknown", id: "x", at: 2), ChatItem(kind: "newer", id: "y", at: 3), text("t", at: 4)]
    #expect(transcriptBlocks(items, receipts: [], turnOpen: false).map(\.id) == ["u", "t"])
  }

  @Test func consecutiveToolCallsFoldIntoOneLine() {
    let items = [user("u", at: 1), tool("a", "Read", "a.ts", at: 2), tool("b", "Read", "b.ts", at: 3), tool("c", "Grep", "x", at: 4), tool("d", "Bash", "pnpm test", at: 5), text("t", at: 6), tool("e", "Read", "c.ts", at: 7)]
    let blocks = transcriptBlocks(items, receipts: [], turnOpen: true)
    #expect(blocks.map(\.id) == ["u", "run-a", "t", "run-e"])
    guard case .steps(let run) = blocks[1] else { Issue.record("no run"); return }
    #expect(zhWords.summary(run) == StepSummary(head: .words("读取了 2 个文件，搜索了 1 次，运行了 1 条命令"), live: nil, failed: nil))
    #expect(run.items.map(\.id) == ["a", "b", "c", "d"])
    #expect(!run.running)
  }

  @Test func aFinishedTurnThatChangedFilesEndsWithItsTotals() {
    let items = [user("u1", at: 1), tool("a", "Edit", "a.ts", at: 2, added: 10, removed: 2), tool("b", "Edit", "a.ts", at: 3, added: 4), tool("c", "Write", "b.ts", at: 4, added: 20),
      text("t", at: 5), user("u2", at: 6), tool("d", "Edit", "c.ts", at: 7, state: "running", added: 1)]
    let blocks = transcriptBlocks(items, receipts: [], turnOpen: true)
    #expect(blocks.map(\.id) == ["u1", "fold-a", "t", "turn-u1", "u2", "run-d"])
    guard case .turn(let turn) = blocks[3], case .fold(let fold) = blocks[1], case .reply(let reply, let meta) = blocks[2] else { Issue.record("no turn"); return }
    #expect(turn == TurnChange(id: "turn-u1", files: 2, added: 34, removed: 2, tools: ["a", "b", "c"], reply: text("t", at: 5)))
    #expect(fold.entries.map(\.id) == ["run-a"])
    #expect(reply.id == "t")
    // The turn has totals: its time and copy go under them, not under the reply.
    #expect(!meta)
    // The open turn (the agent is still at it) has none yet, and is not folded.
    #expect(!blocks.contains { $0.id == "turn-u2" })
  }

  @Test func theLastTurnGetsItsTotalsOnceTheAgentStops() {
    let items = [user("u1", at: 1), tool("a", "Edit", "a.ts", at: 2, added: 3, removed: 1), text("t", at: 3)]
    #expect(transcriptBlocks(items, receipts: [], turnOpen: false).map(\.id) == ["u1", "fold-a", "t", "turn-u1"])
    #expect(transcriptBlocks(items, receipts: [], turnOpen: true).map(\.id) == ["u1", "run-a", "t"])
  }

  @Test func answersSitWhereTheyHappened() {
    let items = [user("u", at: 1), tool("a", "Bash", "pnpm add -D msw", at: 2), tool("b", "Bash", "pnpm test", at: 10)]
    let receipt = Receipt(id: "r1", at: 5, onPhone: true, text: "在这台手机上允许 · pnpm add -D msw")
    let blocks = transcriptBlocks(items, receipts: [receipt], turnOpen: true)
    // The answer splits the run.
    #expect(blocks.map(\.id) == ["u", "run-a", "r1", "run-b"])
  }

  @Test func answersAfterTheLastItemKeepTheirOrder() {
    let items = [user("u", at: 1), text("t", at: 2)]
    let first = Receipt(id: "r1", at: 5, onPhone: true, text: "a")
    let second = Receipt(id: "r2", at: 9, onPhone: false, text: "b")
    #expect(transcriptBlocks(items, receipts: [second, first], turnOpen: true).map(\.id) == ["u", "t", "r1", "r2"])
  }

  @Test func receiptWordsSayWhereAndWhat() {
    let permission = RemotePrompt(kind: "permission", id: "p", sessionId: "s", createdAt: 0, answerable: true, tool: "Bash", summary: "pnpm add -D msw")
    #expect(receiptText(permission, decision: "allow-once", onPhone: true) == "在这台手机上允许 · pnpm add -D msw")
    #expect(receiptText(permission, decision: "deny", onPhone: true) == "在这台手机上拒绝 · pnpm add -D msw")
    #expect(receiptText(permission, decision: nil, onPhone: false) == "在 Mac 上处理 · pnpm add -D msw")
    let q = AgentQuestion(question: "用哪种存储？", multiSelect: false, options: [])
    let question = RemotePrompt(kind: "question", id: "q", sessionId: "s", createdAt: 0, answerable: true, questions: [q])
    #expect(receiptText(question, decision: nil, onPhone: false) == "在 Mac 上回答 · 用哪种存储？")
    // 跳过 (Figma C10): the set answered with none.
    #expect(PhoneCommand.answer(prompt: "q", answers: [:]).decision == "skip")
    #expect(receiptText(question, decision: "skip", onPhone: true) == "在这台手机上跳过 · 用哪种存储？")
  }

  @Test func aFinishedTurnFoldsItsProcessAndKeepsTheLastText() {
    let items = [user("u", at: 1000), ChatItem(kind: "thinking", id: "k", at: 2000, text: "hm", ms: 1000), tool("a", "Read", "a.ts", at: 3000), tool("b", "Grep", "x", at: 4000),
      text("t1", at: 5000), tool("c", "Bash", "ls", at: 6000), text("t2", at: 76000)]
    let blocks = transcriptBlocks(items, receipts: [], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "fold-k", "t2"])
    guard case .fold(let fold) = blocks[1], case .reply(_, let meta) = blocks[2] else { Issue.record("shape"); return }
    // No totals: the time and copy stay under the reply.
    #expect(meta)
    // The same summary rows inside, the first text with the rest of the process, in order.
    #expect(fold.entries.map(\.id) == ["run-k", "t1", "run-c"])
    #expect(fold.ms == 75000)
  }

  @Test func aTurnEndingWithAToolHasAFoldAndNoReply() {
    let items = [user("u", at: 1000), text("t", at: 2000), tool("a", "Read", "a.ts", at: 5000)]
    let blocks = transcriptBlocks(items, receipts: [], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "fold-t"])
    guard case .fold(let fold) = blocks[1] else { Issue.record("no fold"); return }
    #expect(fold.entries.map(\.id) == ["t", "run-a"])
    #expect(fold.ms == 4000)
  }

  @Test func aTurnOfOnlyATextHasNoFold() {
    let blocks = transcriptBlocks([user("u", at: 1), text("t", at: 2)], receipts: [], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "t"])
    guard case .reply(_, let meta) = blocks[1] else { Issue.record("no reply"); return }
    #expect(meta)
  }

  @Test func theOpenLastTurnIsNotFolded() {
    let items = [user("u", at: 1), tool("a", "Read", "a.ts", at: 2), tool("b", "Read", "b.ts", at: 3), text("t", at: 4)]
    let blocks = transcriptBlocks(items, receipts: [], turnOpen: true)
    #expect(blocks.map(\.id) == ["u", "run-a", "t"])
    guard case .item = blocks[2] else { Issue.record("a reply in an open turn"); return }
  }

  @Test func aReceiptInAFinishedTurnLandsInsideTheFold() {
    let items = [user("u", at: 1), tool("a", "Bash", "pnpm add", at: 2), tool("b", "Bash", "pnpm test", at: 10), text("t", at: 12)]
    let receipt = Receipt(id: "r1", at: 5, onPhone: true, text: "x")
    let blocks = transcriptBlocks(items, receipts: [receipt], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "fold-a", "t"])
    guard case .fold(let fold) = blocks[1] else { Issue.record("no fold"); return }
    #expect(fold.entries.map(\.id) == ["run-a", "r1", "run-b"])
  }

  @Test func aTurnWithoutItsUserMessageIsMeasuredFromItsFirstEntry() {
    let items = [tool("a", "Read", "a.ts", at: 1000), text("t", at: 4000)]
    let blocks = transcriptBlocks(items, receipts: [], turnOpen: false)
    #expect(blocks.map(\.id) == ["fold-a", "t"])
    guard case .fold(let fold) = blocks[0] else { Issue.record("no fold"); return }
    #expect(fold.ms == 3000)
  }

  @Test func workedForSaysSecondsMinutesAndHours() {
    #expect(workedFor(59_000) == "工作了 59 秒")
    #expect(workedFor(75_000) == "工作了 1 分 15 秒")
    #expect(workedFor(3_725_000) == "工作了 1 小时 2 分")
  }

  @Test func messageTimeIsTheTimeTodayAndTheDateBefore() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let locale = Locale(identifier: "en_GB")
    func ms(_ day: Int, _ hour: Int, _ minute: Int) -> Double {
      calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!.timeIntervalSince1970 * 1000
    }
    let now = ms(23, 20, 0)
    #expect(messageTime(ms(23, 19, 41), now: now, calendar: calendar, locale: locale) == "19:41")
    #expect(messageTime(ms(22, 19, 41), now: now, calendar: calendar, locale: locale).contains("22"))
    #expect(messageTime(ms(22, 19, 41), now: now, calendar: calendar, locale: locale).contains("19:41"))
    #expect(messageTime(ms(22, 19, 41), now: now, calendar: calendar, locale: locale) != "19:41")
  }

  @Test func aReceiptAfterTheFinalTextDoesNotTakeTheReplyAway() {
    let items = [user("u", at: 1), tool("a", "Read", "a.ts", at: 2), text("t", at: 3)]
    let receipt = Receipt(id: "r1", at: 5, onPhone: true, text: "x")
    let blocks = transcriptBlocks(items, receipts: [receipt], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "fold-a", "t"])
    guard case .fold(let fold) = blocks[1], case .reply = blocks[2] else { Issue.record("shape"); return }
    #expect(fold.entries.map(\.id) == ["run-a", "r1"])
  }

  private func system(_ id: String, at: Double) -> ChatItem { ChatItem(kind: "system", id: id, at: at, text: "interrupted") }

  @Test func aTrailingSystemLineDoesNotHideTheAnswer() {
    let blocks = transcriptBlocks([user("u", at: 1), text("t", at: 2), system("s", at: 3)], receipts: [], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "fold-s", "t"])
    guard case .fold(let fold) = blocks[1], case .reply = blocks[2] else { Issue.record("shape"); return }
    #expect(fold.entries.map(\.id) == ["s"])
  }

  @Test func aSystemLineAndAReceiptAfterTheAnswerBothGoIntoTheFold() {
    let receipt = Receipt(id: "r1", at: 9, onPhone: true, text: "x")
    let blocks = transcriptBlocks([user("u", at: 1), tool("a", "Read", "a.ts", at: 2), text("t", at: 3), system("s", at: 4)], receipts: [receipt], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "fold-a", "t"])
    guard case .fold(let fold) = blocks[1] else { Issue.record("no fold"); return }
    #expect(fold.entries.map(\.id) == ["run-a", "s", "r1"])
  }

  @Test func aTrailingThinkingMeansNoAnswer() {
    let thinking = ChatItem(kind: "thinking", id: "k", at: 3, text: "hm", ms: 1000)
    let blocks = transcriptBlocks([user("u", at: 1), text("t", at: 2), thinking], receipts: [], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "fold-t"])
    #expect(!blocks.contains { if case .reply = $0 { true } else { false } })
  }

  @Test func aTurnOfOnlyReceiptsIsNotFolded() {
    let receipt = Receipt(id: "r1", at: 1, onPhone: false, text: "x")
    #expect(transcriptBlocks([], receipts: [receipt], turnOpen: false).map(\.id) == ["r1"])
    let blocks = transcriptBlocks([user("u", at: 2)], receipts: [Receipt(id: "r2", at: 3, onPhone: true, text: "y")], turnOpen: false)
    #expect(blocks.map(\.id) == ["u", "r2"])
    guard case .receipt = blocks[1] else { Issue.record("receipt kept as is"); return }
  }

  @Test func theTotalsCarryTheReplyWhenThereAreEdits() {
    let edited = transcriptBlocks([user("u", at: 1), tool("a", "Edit", "a.ts", at: 2, added: 1), text("t", at: 3)], receipts: [], turnOpen: false)
    guard case .reply(let answer, let meta) = edited[2], case .turn(let turn) = edited[3] else { Issue.record("shape"); return }
    #expect(!meta)
    #expect(turn.reply == answer)
    let plain = transcriptBlocks([user("u", at: 1), tool("a", "Read", "a.ts", at: 2), text("t", at: 3)], receipts: [], turnOpen: false)
    guard case .reply(_, let plainMeta) = plain[2] else { Issue.record("shape"); return }
    #expect(plainMeta)
    #expect(plain.count == 3)
  }
}

@Suite struct StepSummaryTests {
  private func thinking(_ id: String, ms: Double? = nil) -> ChatItem { ChatItem(kind: "thinking", id: id, at: 0, text: "hm", ms: ms) }
  private func call(_ id: String, _ name: String, _ arg: String, state: String = "ok") -> ChatItem { tool(id, name, arg, at: 0, state: state) }
  private func run(_ items: [ChatItem]) -> StepRun { StepRun(id: "run-\(items[0].id)", items: items) }

  @Test func oneCallIsItsVerbAndTargetAndThinkingIsNotCounted() {
    let summary = zhWords.summary(run([thinking("k", ms: 4000), call("a", "Read", "playwright.config.ts")]))
    #expect(summary == StepSummary(head: .call(ToolPhrase(verb: "读取", target: "playwright.config.ts")), live: nil, failed: nil))
  }

  @Test func thinkingAloneSaysHowLong() {
    func words(_ ms: Double?) -> StepSummary.Head { zhWords.summary(run([thinking("k", ms: ms)])).head }
    #expect(words(2600) == .words("思考了 3s"))
    #expect(words(100) == .words("思考了 1s"))
    #expect(words(59_000) == .words("思考了 59s"))
    #expect(words(65_000) == .words("思考了 1m 5s"))
    #expect(words(nil) == .words("思考了"))
    // Two thoughts in a row are one line, their time added up.
    #expect(zhWords.summary(run([thinking("k", ms: 2000), thinking("l", ms: 3000)])).head == .words("思考了 5s"))
  }

  @Test func kindsComeInTheOrderTheyFirstDidAndFilesCountOnce() {
    let items = [call("a", "Bash", "ls"), thinking("k", ms: 1000), call("b", "Read", "a.ts"), call("c", "Read", "a.ts"), call("d", "Read", "b.ts"),
      call("e", "Bash", "ls"), call("f", "Glob", "*.ts"), call("g", "Grep", "x"), call("h", "Edit", "a.ts", state: "error")]
    let summary = zhWords.summary(run(items))
    #expect(summary.head == .words("运行了 2 条命令，读取了 2 个文件，搜索了 2 次，编辑了 1 个文件"))
    #expect(summary.failed == "1 个失败")
  }

  @Test func anEditIsCountedByTheFileItsDiffNames() {
    let items = [tool("a", "Edit", "one", at: 0, added: 1), ChatItem(kind: "tool", id: "b", at: 0, name: "Edit", arg: "two", state: "ok",
      diff: ToolDiff(path: "one", hunks: [], added: 2, removed: 3, truncated: false))]
    let steps = run(items)
    #expect(zhWords.summary(steps).head == .words("编辑了 1 个文件"))
    #expect(steps.added == 3)
    #expect(steps.removed == 3)
  }

  @Test func anUnknownToolKeepsItsName() {
    #expect(zhWords.summary(run([call("a", "figma", "node"), call("b", "figma", "node"), call("c", "Skill", "tdd")])).head
      == .words("用了 figma 2 次，用了 Skill tdd"))
    #expect(zhWords.phrase(call("a", "figma", "node")) == ToolPhrase(verb: "figma", target: "node"))
    #expect(zhWords.icon("figma") == "wrench")
    #expect(zhWords.icon("Read") == "file-text")
    #expect(zhWords.group([call("a", "Skill", "tdd"), call("b", "Skill", "grill")]) == "用了 2 个 Skill")
  }

  @Test func withoutATableToolsKeepTheirNamesAndPlainNumbers() {
    let words = ToolText(words: nil, language: .zh)
    let summary = words.summary(run([call("a", "Read", "a.ts"), call("b", "Read", "b.ts", state: "error"), call("c", "Bash", "ls")]))
    #expect(summary == StepSummary(head: .words("Read 2 · Bash 1"), live: nil, failed: "✕ 1"))
    #expect(words.phrase(call("a", "Read", "a.ts")) == ToolPhrase(verb: "Read", target: "a.ts"))
    #expect(words.icon("Read") == "wrench")
    #expect(words.thought(4000) == "4s")
  }

  @Test func aRunningCallFollowsTheSummary() {
    let two = run([call("a", "Edit", "a.ts"), call("b", "Bash", "xcodebuild test", state: "running")])
    #expect(two.running)
    #expect(zhWords.summary(two) == StepSummary(head: .words("编辑了 1 个文件，运行了 1 条命令"), live: ToolPhrase(verb: "运行", target: "xcodebuild test"), failed: nil))
    // One call running is the line itself, not said twice.
    let one = run([call("b", "Bash", "ls", state: "running")])
    #expect(zhWords.summary(one) == StepSummary(head: .call(ToolPhrase(verb: "运行", target: "ls")), live: nil, failed: nil))
  }

  @Test func englishWords() {
    let steps = run([call("a", "Read", "a.ts"), call("b", "Read", "b.ts", state: "error"), call("c", "Bash", "ls", state: "running")])
    #expect(enWords.summary(steps) == StepSummary(head: .words("Read 2 files, Ran 1 command"), live: ToolPhrase(verb: "Run", target: "ls"), failed: "1 failed"))
    #expect(enWords.thought(65_000) == "Thought for 1m 5s")
  }

  @Test func subagentsAndQuestionsKeepTheirOwnRowAndSplitARun() {
    for name in ["Agent", "Task", "Subagent", "AskUserQuestion", "ExitPlanMode"] {
      let items = [user("u", at: 1), tool("a", "Read", "a.ts", at: 2), tool("x", name, "…", at: 3), thinking("k"), tool("b", "Read", "b.ts", at: 4)]
      let blocks = transcriptBlocks(items, receipts: [], turnOpen: true)
      #expect(blocks.map(\.id) == ["u", "run-a", "x", "run-k"])
      guard case .item = blocks[2] else { Issue.record("\(name) was folded"); return }
    }
  }

  @Test func theCallAPermissionWaitsOnKeepsItsOwnRow() {
    let items = [user("u", at: 1), tool("a", "Read", "a.ts", at: 2), tool("b", "Bash", "pnpm add", at: 3, state: "running"),
      tool("c", "TodoWrite", "2 items", at: 4)]
    let permission = RemotePrompt(kind: "permission", id: "p", sessionId: "s", createdAt: 0, answerable: true, tool: "Bash")
    let question = RemotePrompt(kind: "question", id: "q", sessionId: "s", createdAt: 0, answerable: true)
    #expect(waitingToolId(items, prompts: [permission]) == "b")
    #expect(waitingToolId(items, prompts: [question]) == nil)
    #expect(waitingToolId([tool("a", "Read", "a.ts", at: 1)], prompts: [permission]) == nil)
    #expect(transcriptBlocks(items, receipts: [], turnOpen: true, waiting: "b").map(\.id) == ["u", "run-a", "b", "run-c"])
  }

  @Test func oneOfAKindHasItsOwnWords() {
    let one = [call("a", "Bash", "ls"), call("b", "figma", "node"), call("c", "TodoWrite", "2 items")]
    #expect(enWords.group(one) == "Ran 1 command, Used figma once, Updated tasks")
    #expect(enWords.group(one + [call("d", "Bash", "ls"), call("e", "figma", "node")]) == "Ran 2 commands, Used figma 2 times, Updated tasks")
    #expect(enWords.group([call("a", "Skill", "tdd"), call("b", "Read", "a.ts")]) == "Used Skill tdd, Read 1 file")
  }

  @Test func aTableWithoutTheWordsForOneUsesTheOthers() throws {
    var table = try #require(JSONSerialization.jsonObject(with: Data(toolWordsJSON.utf8)) as? [String: Any])
    var en = try #require(table["en"] as? [String: Any])
    en["groupOne"] = nil
    en["otherToolOne"] = nil
    table["en"] = en
    let words = try JSONDecoder().decode(Shared.ToolWords.self, from: JSONSerialization.data(withJSONObject: table))
    #expect(ToolText(words: words, language: .en).group([call("a", "Bash", "ls"), call("b", "figma", "x")]) == "Ran 1 commands, Used figma 1 times")
  }

  @Test func onlyALoneThoughtOpensStraightToItsText() {
    #expect(run([thinking("k", ms: 1000)]).loneThought?.id == "k")
    #expect(run([thinking("k"), thinking("l")]).loneThought == nil)
    #expect(run([thinking("k"), call("a", "Read", "a.ts")]).loneThought == nil)
    #expect(run([call("a", "Read", "a.ts")]).loneThought == nil)
  }

  @Test func theEndOfASingleCallRowSaysOnlyItsFailure() {
    let item = ChatItem(kind: "tool", id: "a", at: 0, name: "Bash", arg: "pnpm test", state: "error", output: "12 tests failed\nexit 1")
    #expect(zhWords.summary(run([item])) == StepSummary(head: .call(ToolPhrase(verb: "运行", target: "pnpm test")), live: nil, failed: "1 个失败"))
  }

  @Test func theCallTheRunRowNamesIsNotSaidTwice() {
    let items = [call("a", "Edit", "a.ts"), call("b", "Bash", "xcodebuild test", state: "running")]
    #expect(runRowCall(items, running: true, action: "运行 xcodebuild test") == "b")
    #expect(runRowCall(items, running: true, action: nil) == nil)
    #expect(runRowCall(items, running: false, action: "运行 xcodebuild test") == nil)
    #expect(runRowCall(items + [thinking("k")], running: true, action: "运行 xcodebuild test") == nil)
    #expect(zhWords.summary(run(items), runCall: "b").live == nil)
    // Another call still running is said.
    let two = [call("c", "Bash", "sleep 9", state: "running")] + items
    #expect(zhWords.summary(run(two), runCall: "b").live == ToolPhrase(verb: "运行", target: "sleep 9"))
    // A lone running call stays the words of its row, which are swept.
    #expect(zhWords.summary(run([items[1]]), runCall: "b").head == .call(ToolPhrase(verb: "运行", target: "xcodebuild test")))
  }

  @Test func onlyARunThatIsOneCallGoesStraightToItsDetail() {
    #expect(run([call("a", "Read", "a.ts")]).onlyCall?.id == "a")
    // A thought beside the call opens in place: it would be out of reach otherwise.
    #expect(run([thinking("k"), call("a", "Read", "a.ts")]).onlyCall == nil)
    #expect(run([call("a", "Read", "a.ts"), call("b", "Read", "b.ts")]).onlyCall == nil)
    #expect(run([thinking("k")]).onlyCall == nil)
  }

  @Test func everyFileOfAChangeCounts() throws {
    let json = #"""
    {"kind":"tool","id":"a","at":1,"name":"Edit","arg":"a.ts","state":"ok",
     "diff":{"path":"a.ts","hunks":[],"added":1,"removed":0,"truncated":false},
     "files":[{"path":"a.ts","hunks":[],"added":1,"removed":0,"truncated":false},{"path":"b.ts","hunks":[],"added":4,"removed":2,"truncated":false}],
     "parent":"p"}
    """#
    let item = try JSONDecoder().decode(ChatItem.self, from: Data(json.utf8))
    #expect(item.parent == "p")
    let steps = run([item, call("b", "Edit", "b.ts")])
    #expect(zhWords.summary(steps).head == .words("编辑了 2 个文件"))
    #expect(steps.added == 5)
    #expect(steps.removed == 2)
  }

  @Test func aSubagentsOwnItemsAreNotDrawn() {
    let inner = ChatItem(kind: "tool", id: "in", at: 3, name: "Edit", arg: "x.ts", state: "running",
      diff: ToolDiff(path: "x.ts", hunks: [], added: 7, removed: 0, truncated: false), parent: "x")
    let words = ChatItem(kind: "text", id: "w", at: 4, text: "inside", parent: "x")
    let items = [user("u", at: 1), tool("x", "Agent", "look", at: 2), inner, words]
    #expect(transcriptBlocks(items, receipts: [], turnOpen: true).map(\.id) == ["u", "x"])
    // The finished turn's totals still count what the subagent changed; its words are not the answer.
    let finished = transcriptBlocks(items, receipts: [], turnOpen: false)
    #expect(finished.map(\.id) == ["u", "fold-x", "turn-u"])
    guard case .turn(let turn) = finished.last else { Issue.record("no totals"); return }
    #expect(turn.added == 7)
    // The run row names the last call of the conversation itself.
    #expect(runRowCall([tool("b", "Bash", "ls", at: 1, state: "running"), words], running: true, action: "运行 ls") == "b")
  }

  @Test func aDurationNoClockCouldGiveDoesNotTrap() {
    #expect(zhWords.thought(1e30) == "思考了 16666666m 40s")
    #expect(zhWords.thought(-5) == "思考了")
    #expect(zhWords.thought(.nan) == "思考了")
    #expect(zhWords.thought(.infinity) == "思考了")
    #expect(workedFor(1e30) == "工作了 277,777 小时 46 分")
    #expect(workedFor(-5) == "工作了 0 秒")
    #expect(workedFor(.nan) == "工作了 0 秒")
  }

  @Test func callsWithoutATargetCountAsOne() {
    let bare = [ChatItem(kind: "tool", id: "a", at: 0, name: "Read"), ChatItem(kind: "tool", id: "b", at: 0, name: "Read")]
    #expect(zhWords.group(bare) == "读取了 1 个文件")
  }

  @Test func aThoughtWithoutWordsOpensNothing() {
    let empty = ChatItem(kind: "thinking", id: "k", at: 0, text: "", ms: 1000)
    let none = ChatItem(kind: "thinking", id: "l", at: 0)
    #expect(!run([empty]).openable)
    #expect(!run([empty, none]).openable)
    #expect(run([empty, thinking("m")]).openable)
    // Beside one call it is nothing to read: the tap goes to the call.
    let steps = run([empty, call("a", "Read", "a.ts"), none])
    #expect(steps.onlyCall?.id == "a")
    #expect(steps.openable)
  }
}
