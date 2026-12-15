import Foundation
import Testing

@testable import WaviKit

// Replays Vectors/dispatch-window.json, written by src/shared/dispatch-window.vectors.test.ts.
private func cases(_ section: String) -> [OrderedCase] { OrderedCase.list("dispatch-window", section) }

private func result(_ value: WaviResult?) -> String {
  guard let value else { return "null" }
  return value.json.stringify()
}

private func both(_ c: OrderedCase, _ f: (Lang) -> String) {
  for (key, lang) in [("zh", Lang.zh), ("en", Lang.en)] {
    #expect(f(lang) == c["out"]?.object?[key]?.string, "\(key)")
  }
}

private func bothResult(_ c: OrderedCase, _ f: (Lang) -> WaviResult?) {
  for (key, lang) in [("zh", Lang.zh), ("en", Lang.en)] {
    #expect(result(f(lang)) == OrderedJSON.text(c["out"]?.object?[key]), "\(key)")
  }
}

private func strings(_ value: OrderedJSON?) -> [String] { value?.array?.compactMap(\.string) ?? [] }
private func int(_ value: OrderedJSON?) -> Int { Int(value?.number ?? 0) }

private func report(_ raw: OrderedJSON?) -> ChildReport { ChildReport.sanitize(raw)! }

private func reportList(_ raw: OrderedJSON?) -> [ChildReport] { raw?.array?.map { report($0) } ?? [] }

@Suite struct DispatchWindowTests {
  @Test(arguments: cases("startRefusal")) func startRefusal(_ c: OrderedCase) {
    let i = c["input"]!.object!
    bothResult(c) { lang in
      Dispatch.startRefusal(
        depth: int(i["depth"]), toolsOn: i["toolsOn"]?.bool == true, openTasks: strings(i["openTasks"]),
        treeSize: int(i["treeSize"]), task: i["task"]?.string ?? "", lang: lang)
    }
  }

  @Test(arguments: cases("adoptRefusal")) func adoptRefusal(_ c: OrderedCase) {
    let i = c["input"]!.object!
    bothResult(c) { lang in
      Dispatch.adoptRefusal(
        toolsOn: i["toolsOn"]?.bool == true, leader: i["leader"]?.bool == true, isSelf: i["self"]?.bool == true,
        kind: AgentKind(rawValue: i["kind"]!.string!)!, dispatchedBy: i["dispatchedBy"]?.bool == true,
        archived: i["archived"]?.bool == true, exited: i["exited"]?.bool == true,
        subtreeSize: int(i["subtreeSize"]), subtreeDepth: int(i["subtreeDepth"]),
        openTasks: strings(i["openTasks"]), treeSize: int(i["treeSize"]), task: i["task"]?.string ?? "", lang: lang)
    }
  }

  @Test(arguments: cases("childUi")) func childUi(_ c: OrderedCase) {
    let installed = Set(strings(c["installed"]))
    let out = Dispatch.childUi(
      agent: CliAgent(rawValue: c["agent"]!.string!)!, requested: c["requested"]?.string.flatMap(SessionUi.init),
      parentUi: SessionUi(rawValue: c["parentUi"]!.string!)!, installed: { installed.contains($0) })
    #expect(out.ui.rawValue == c["out"]?.object?["ui"]?.string)
    #expect(out.note == c["out"]?.object?["note"]?.string)
  }

  @Test(arguments: cases("planChild")) func planChild(_ c: OrderedCase) {
    let item = c["item"]!.object!
    let values = c["random"]!.array!.compactMap(\.number)
    var at = 0
    let plan = Dispatch.planChild(
      item: PendingStart.Item(
        agent: CliAgent(rawValue: item["agent"]!.string!)!, task: item["task"]!.string!,
        title: item["title"]!.string!, model: item["model"]?.string,
        base: WaviBase(rawValue: item["base"]!.string!)!, gui: item["ui"] == .string("gui")),
      root: "/repo", base: "main", from: "/repo/wt", prefix: c["prefix"]!.string!, branches: strings(c["branches"]),
      worktreesDir: "/home/.tr/worktrees/repo", takenFolders: strings(c["takenFolders"]),
      prepare: c["prepare"]?.bool == true,
      random: {
        defer { at += 1 }
        return values[at % values.count]
      })
    let out = c["out"]!.object!
    #expect(plan.branch == out["branch"]?.string)
    #expect(plan.path == out["path"]?.string)
    #expect(plan.request.json.stringify() == OrderedJSON.text(out["request"]))
  }

  @Test(arguments: cases("childBrief")) func childBrief(_ c: OrderedCase) {
    let i = c["input"]!.object!
    let card = i["card"]?.object.map { (seq: int($0["seq"]), title: $0["title"]!.string!) }
    both(c) { lang in
      Dispatch.childBrief(
        task: i["task"]!.string!, parentTitle: i["parentTitle"]!.string!,
        parentAgent: CliAgent(rawValue: i["parentAgent"]!.string!)!, depth: int(i["depth"]),
        branch: i["branch"]!.string!, base: i["base"]!.string!, snapshot: i["snapshot"]?.bool == true,
        leader: i["leader"]?.bool == true, card: card, lang: lang)
    }
  }

  @Test(arguments: cases("adoptBrief")) func adoptBrief(_ c: OrderedCase) {
    let i = c["input"]!.object!
    both(c) { lang in
      Dispatch.adoptBrief(
        task: i["task"]!.string!, leaderTitle: i["leaderTitle"]!.string!,
        leaderAgent: CliAgent(rawValue: i["leaderAgent"]!.string!)!, depth: int(i["depth"]), lang: lang)
    }
  }

  @Test(arguments: cases("diffSummaryText")) func diffSummaryText(_ c: OrderedCase) {
    let i = c["input"]!.object!
    both(c) {
      Dispatch.diffSummaryText(added: int(i["added"]), removed: int(i["removed"]), files: int(i["files"]), lang: $0)
    }
  }

  @Test func childEvent() {
    func view(_ raw: OrderedJSON?) -> ChildView {
      let o = raw!.object!
      return ChildView(
        status: SessionStatus(rawValue: o["status"]!.string!)!, exited: o["exited"]?.bool == true,
        finishedAt: o["finishedAt"]?.number)
    }
    for c in cases("childEvent") {
      let out = Dispatch.childEvent(prev: view(c["prev"]), next: view(c["next"]))
      #expect(out?.rawValue == c["out"]?.string, "\(c.name)")
    }
  }

  @Test(arguments: cases("reportText")) func reportText(_ c: OrderedCase) {
    let i = c["input"]!.object!
    let running = i["running"]?.array?.compactMap { $0.object?["title"]?.string } ?? []
    both(c) { Dispatch.reportText(reportList(i["reports"]), running: running, lang: $0) }
  }

  @Test(arguments: cases("noticeText")) func noticeText(_ c: OrderedCase) {
    let i = c["input"]!.object!
    let children = (i["children"]?.array ?? []).map { raw in
      let o = raw.object!
      return StartedChild(
        id: o["id"]!.string!, agent: CliAgent(rawValue: o["agent"]!.string!)!, title: o["title"]!.string!,
        branch: o["branch"]!.string!, adopted: o["adopted"]?.bool == true)
    }
    let missed = (i["notAdopted"]?.array ?? []).map { raw in
      let o = raw.object!
      return NotAdopted(id: o["id"]!.string!, title: o["title"]!.string!, reason: o["reason"]!.string!)
    }
    let outcome = ConfirmOutcome(rawValue: i["outcome"]!.string!)!
    both(c) { Dispatch.noticeText(outcome, children: children, notAdopted: missed, lang: $0) }
  }

  @Test func queue() {
    func queue(_ raw: OrderedJSON?) -> ReportQueue { ReportQueue.sanitize(raw)! }
    func check(_ take: ReportTake, _ raw: OrderedJSON?, _ name: String) {
      let o = raw!.object!
      switch take {
      case .none(let q): #expect(o["kind"]?.string == "none" && q == queue(o["queue"]), "\(name)")
      case .wait(let q, let ms):
        #expect(o["kind"]?.string == "wait" && q == queue(o["queue"]) && ms == o["ms"]?.number, "\(name)")
      case .send(let q, let batch):
        #expect(o["kind"]?.string == "send" && q == queue(o["queue"]) && batch == reportList(o["batch"]), "\(name)")
      case .held(let q): #expect(o["kind"]?.string == "held" && q == queue(o["queue"]), "\(name)")
      }
    }
    var q = ReportQueue.empty
    for c in cases("queue") {
      let op = c["op"]!.string!
      if op.hasPrefix("enqueue") {
        q = Dispatch.enqueueReport(q, report(c["report"]), now: c["now"]!.number!)
        #expect(q == queue(c["queue"]), "\(op)")
      } else if op == "ack s-c" {
        q = Dispatch.enqueueReport(
          q, ChildReport(childId: "s-c", title: "Fix login", agent: .claude, event: .report, branch: "jacob/fix-login"),
          now: 7000)
        q = Dispatch.ackReport(q, childId: "s-c")
        #expect(q == queue(c["queue"]), "\(op)")
      } else if op == "ack none" {
        q = Dispatch.ackReport(q, childId: "s-none")
        #expect(q == queue(c["queue"]), "\(op)")
      } else if op == "take 3000" {
        check(Dispatch.takeDue(q, now: 3000), c["take"], op)
      } else if op == "take 6000" {
        let take = Dispatch.takeDue(q, now: 6000)
        check(take, c["take"], op)
        if case .send(let next, _) = take { q = next }
      } else {
        let input = queue(c["input"])
        let now = c["now"]!.number!
        check(Dispatch.takeDue(input, now: now), c["take"], op)
        #expect(Dispatch.wakesThisHour(input, now: now) == int(c["wakes"]), "\(op)")
      }
    }
  }

  @Test func smallTexts() {
    for c in cases("tellLabel") { #expect(Dispatch.tellLabel(c["input"]!.string!) == c["out"]?.string, "\(c.name)") }
    for c in cases("messagePage") {
      let page = Dispatch.messagePage(c["message"]!.string!, offset: int(c["offset"]))
      #expect(page.text == c["out"]?.object?["text"]?.string, "\(c.name)")
      #expect(page.nextOffset.map(Double.init) == c["out"]?.object?["nextOffset"]?.number, "\(c.name)")
    }
    for c in cases("confirmHead") {
      both(c) { Dispatch.confirmHead(starts: int(c["starts"]), adopts: int(c["adopts"]), lang: $0) }
    }
    // The GUI graph's own header (gui/Dispatch.tsx `wants`; not in the vectors: the TS builds it in the component).
    #expect(Dispatch.graphHead(starts: 2, adopts: 1, lang: .zh) == "想开 2 个会话 · 想接管 1 个会话")
    #expect(Dispatch.graphHead(starts: 2, adopts: 0, lang: .zh) == "想开 2 个会话")
    #expect(Dispatch.graphHead(starts: 0, adopts: 1, lang: .zh) == "想接管 1 个会话")
    #expect(
      Dispatch.graphHead(starts: 1, adopts: 1, lang: .en) == "Wants to open 1 session · wants to take over 1 session")
    for c in cases("maySendNow") {
      let out = Dispatch.maySendNow(
        status: SessionStatus(rawValue: c["status"]!.string!)!, lastKeyAt: c["lastKeyAt"]?.number,
        draft: c["draft"]?.bool == true, now: c["now"]!.number!)
      #expect(out == c["out"]?.bool, "\(c.name)")
    }
  }

  /// Not in the vectors (the TS leaves such a child out without a word): a confirmed start Wavi could not add is said.
  @Test func noticeSaysWhatCouldNotStart() {
    let started = StartedChild(id: "s-a", agent: .claude, title: "Fix login", branch: "wavi/fix-login")
    let missed = NotAdopted(id: "s-b", title: "Notes", reason: "Wavi could not add the session.")
    let some = Dispatch.noticeText(.started, children: [started], notStarted: [missed], lang: .en)
    #expect(some.contains("- id s-a · claude"))
    #expect(some.contains("These could not be started:\n- Not started: s-b “Notes”: Wavi could not add the session."))
    #expect(some.hasSuffix(DispatchText.en.noticeStartedFooter))
    let none = Dispatch.noticeText(.started, children: [], notStarted: [missed], lang: .zh)
    #expect(
      none
        == "\(DispatchText.zh.noticeHeader) \(DispatchText.zh.noticeNoneStarted)\n- 没有开始 s-b「Notes」：Wavi could not add the session."
    )
    // Without one, the notice is the TS's.
    #expect(
      Dispatch.noticeText(.started, children: [started], lang: .en)
        == Dispatch.noticeText(.started, children: [started], notStarted: [], lang: .en))
  }
}
