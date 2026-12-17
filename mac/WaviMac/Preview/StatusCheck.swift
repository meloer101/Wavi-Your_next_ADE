// Debug builds only: `-WaviStatusCheck <out.json>` checks the session tabs and live status from inside the app, then
// quits (0 when every check passed): the notification and badge rules on fixed inputs; a StatusStore fed injected agent
// events (status, badge, which changes notify, coalesced finishes); and the main window itself: a status change
// redraws only its row and tab, the Dock badge counts the preview's sessions that need you, and the tab keys (⌃Tab,
// ⌃⇧Tab, ⇧⌘] / ⇧⌘[, ⌘1–⌘9, ⌘W with its confirmation) sent to the window move and close as the Electron app does. Keys go
// to `window.sendEvent`; nothing needs focus, and nothing is posted to Notification Center. A notification click goes in
// where the notification centre's delegate hands it on, and shows its session (or the overview) in front.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviKit

  @MainActor
  enum StatusCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviStatusCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          // 138A's text is Chinese: the notifications, statuses and times are checked as the 中文 UI writes them.
          let results = await CheckExit.inChinese {
            var results = rules()
            results += store()
            results += kept()
            results += screenErrors()
            results += await window()
            return results
          }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    // MARK: Pure rules

    private static func rules() -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let cases: [(AgentStatus, AgentStatus, Bool, NoticeAction)] = [
        (.running, .needsYou, false, .now),
        (.running, .error, false, .now),
        (.running, .doneUnread, false, .coalesce),
        (.running, .needsYou, true, .none),
        (.running, .doneUnread, true, .none),
        (.running, .idle, false, .none),
        (.needsYou, .running, false, .none),
        (.needsYou, .needsYou, false, .none),
        (.idle, .exited, false, .none),
      ]
      let notices = cases.map { StatusRules.notice(from: $0.0, to: $0.1, lookedAt: $0.2) }
      check(
        "notify: needs-you and error at once, finished turns coalesced, never the session looked at",
        notices == cases.map(\.3),
        zip(cases, notices).map { "\($0.0.0.rawValue)→\($0.0.1.rawValue) looked \($0.0.2): \($0.1)" }
          .joined(separator: "; "))
      let pending = StatusRules.stillDone(
        ["a", "b", "c"], status: { ["a": .doneUnread, "b": .idle, "c": .doneUnread][$0] }, lookedAt: { $0 == "c" })
      check("a coalesced finish drops sessions read or moved on meanwhile", pending == ["a"], "\(pending)")
      let one = StatusRules.single(
        id: "s", title: StatusRules.noticeTitle(session: "补 auth 的测试", project: "acme-web"), status: .needsYou,
        action: "等你确认：运行 pnpm lint", reply: nil)
      check(
        "one session's notification: 项目 · 会话, the status and the ask",
        one == StatusNotification(title: "acme-web · 补 auth 的测试", body: "等你处理 · 等你确认：运行 pnpm lint", tag: "s"),
        "\(one)")
      let done = StatusRules.single(id: "s", title: "t", status: .doneUnread, action: nil, reply: "测试都过了")
      check("a finished turn's notification carries its last reply", done.body == "已完成 · 测试都过了", done.body)
      let merged = StatusRules.merged(titles: ["a · x", "a · y"])
      check(
        "turns finishing together share one notification that opens the overview",
        merged == StatusNotification(title: "2 个会话已完成", body: "a · x、a · y", tag: StatusRules.overviewTag),
        "\(merged)")
      let counted = StatusRules.badgeCount([.needsYou, .error, .doneUnread, .running, .idle, .exited])
      check(
        "badge counts needs-you, error and unread done; empty at 0",
        counted == 3 && StatusRules.badgeLabel(0) == "" && StatusRules.badgeLabel(3) == "3",
        "count \(counted), labels \(quoted(StatusRules.badgeLabel(0))) / \(quoted(StatusRules.badgeLabel(3)))")
      let tabs = ["a", "b", "c"]
      let steps = [
        TabRules.step(tabs, from: "a", by: 1), TabRules.step(tabs, from: "c", by: 1),
        TabRules.step(tabs, from: "a", by: -1), TabRules.step(["a"], from: "a", by: 1),
        TabRules.step(tabs, from: "x", by: 1),
      ]
      check(
        "tab steps wrap round; none with one tab or outside the worktree",
        steps == ["b", "a", "c", nil, nil], "\(steps)")
      let next = [
        TabRules.neighbour(closing: "b", tabs: tabs, all: ["a", "b", "c", "d"]),
        TabRules.neighbour(closing: "c", tabs: tabs, all: ["a", "b", "c", "d"]),
        TabRules.neighbour(closing: "x", tabs: ["x"], all: ["a", "x", "d"]),
        TabRules.neighbour(closing: "x", tabs: ["x"], all: ["a", "x"]),
        TabRules.neighbour(closing: "x", tabs: ["x"], all: ["x"]),
      ]
      check(
        "closing picks the next tab, else the previous, else the session in its place in the list",
        next == ["c", "b", "d", "a", nil], "\(next)")
      let nth = [TabRules.nth(1, visible: tabs), TabRules.nth(3, visible: tabs), TabRules.nth(4, visible: tabs)]
      check("⌘N picks the nth session shown", nth == ["a", "c", nil], "\(nth)")
      let ages = [40.0, 240, 10_800, 172_800].map(StatusRules.elapsed)
      check("the time column reads as 138A", ages == ["40 秒", "4 分钟", "3 小时", "2 天"], "\(ages)")
      return results
    }

    // MARK: A store fed injected events

    private static func store() -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let store = StatusStore()
      var clock = 1_000_000.0
      var posted: [StatusNotification] = []
      var badges: [Int] = []
      var waiting: [@MainActor () -> Void] = []
      store.lang = .zh
      store.now = { clock }
      store.noticeTitle = { "p · \($0)" }
      store.post = { posted.append($0) }
      store.setBadge = { badges.append($0) }
      store.later = { _, run in waiting.append(run) }
      func agent(_ status: AgentStatus) -> SessionState {
        SessionState(
          kind: .agent(.claude), now: clock, options: .init(status: status, lastActivityAt: clock, phase: .ready))
      }
      for id in ["a", "b", "c", "d"] { store.track(id, state: agent(.idle), fallback: "") }
      store.setViewing(shown: ["a"], focused: true)
      let bash: [String: JSONValue] = ["command": .string("pnpm lint")]
      clock += 1000
      store.handle("b", .toolStart(tool: "Bash", input: bash, agentId: nil))
      check(
        "a tool call makes the session run with its action",
        store.state("b")?.status == .running && store.live("b").glyph == .running
          && store.live("b").action == "运行 pnpm lint" && store.live("b").since == clock,
        "status \(store.state("b")?.status.rawValue ?? "nil"), glyph \(store.live("b").glyph), "
          + "action \(quoted(store.live("b").action)), since \(store.live("b").since ?? -1)")
      store.handle("b", .permissionRequest(tool: "Bash", input: bash, agentId: nil))
      check(
        "a permission dialog makes it wait on you, badge 1, notified at once",
        store.live("b").glyph == .waiting && store.badge == 1
          && posted == [StatusNotification(title: "p · b", body: "等你处理 · 等你确认：运行 pnpm lint", tag: "b")],
        "glyph \(store.live("b").glyph), badge \(store.badge), posted \(posted)")
      posted = []
      store.handle("a", .promptSubmit(prompt: "hi"))
      store.handle("a", .stop(message: "好了", workflows: nil))
      check(
        "a turn finished in the session looked at is read: idle, no notification",
        store.state("a")?.status == .idle && posted.isEmpty && store.badge == 1 && store.live("a").action == "好了",
        "status \(store.state("a")?.status.rawValue ?? "nil"), posted \(posted.count), badge \(store.badge)")
      for id in ["c", "d"] {
        store.handle(id, .promptSubmit(prompt: "go"))
        store.handle(id, .stop(message: "\(id) 完成", workflows: nil))
      }
      let held = posted.count
      for run in waiting { run() }
      waiting = []
      check(
        "two turns finishing together: nothing at first, then one merged notification",
        held == 0 && posted == [StatusNotification(title: "2 个会话已完成", body: "p · c、p · d", tag: "overview")]
          && store.badge == 3,
        "held \(held), posted \(posted), badge \(store.badge)")
      posted = []
      store.setViewing(shown: ["c"], focused: true)
      check(
        "showing a finished session marks it read",
        store.state("c")?.status == .idle && store.live("c").glyph == .idle && store.badge == 2,
        "status \(store.state("c")?.status.rawValue ?? "nil"), badge \(store.badge)")
      store.setViewing(shown: ["a"], focused: false)
      store.handle("a", .promptSubmit(prompt: "again"))
      store.handle("a", .stop(message: "又好了", workflows: nil))
      store.handle("d", .promptSubmit(prompt: "more"))
      store.handle("d", .stop(message: "d 又完成", workflows: nil))
      store.setViewing(shown: ["d"], focused: true)
      for run in waiting { run() }
      waiting = []
      check(
        "with the window not focused the shown session notifies too; one read during the wait drops out",
        posted == [StatusNotification(title: "p · a", body: "已完成 · 又好了", tag: "a")],
        "posted \(posted)")
      let before = badges.count
      store.forget("b")
      check(
        "a closed session leaves the badge", store.badge == 1 && badges.count == before + 1,
        "badge \(store.badge), badge updates \(badges)")
      return results
    }

    // MARK: Kept across a relaunch (ROADMAP N6 G3)

    /// A store as the checks drive it: their clock, nothing posted to Notification Center.
    private static func checkStore(_ clock: @escaping () -> Double, posted: @escaping (StatusNotification) -> Void)
      -> StatusStore
    {
      let store = StatusStore()
      store.lang = .zh
      store.now = clock
      store.post = posted
      store.setBadge = { _ in }
      store.later = { _, _ in }
      return store
    }

    private static func kept() -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let file = NSTemporaryDirectory() + "wavi-status-check-\(UUID().uuidString.prefix(8)).json"
      defer { try? FileManager.default.removeItem(atPath: file) }
      var clock = 2_000_000.0
      var posted: [StatusNotification] = []
      let ids = ["run", "done", "ask", "back", "gone", "fresh"]
      func notStarted(_ kind: AgentKind = .agent(.claude)) -> SessionState {
        SessionState(kind: kind, now: clock, options: .init(phase: .notStarted))
      }
      let bash: [String: JSONValue] = ["command": .string("pnpm lint")]

      // The run before ⌘Q: one running a tool, one finished unread, one asking, one whose agent went back to the shell.
      let first = checkStore({ clock }, posted: { posted.append($0) })
      first.keep(in: file)
      for id in ids { first.track(id, state: notStarted(), fallback: "") }
      for id in ids { first.signal(id, .launch) }
      for id in ids { first.handle(id, .sessionStart(agentSessionId: nil)) }
      clock += 1000
      for id in ["run", "gone", "fresh"] { first.handle(id, .toolStart(tool: "Bash", input: bash, agentId: nil)) }
      first.handle("done", .promptSubmit(prompt: "go"))
      first.handle("done", .stop(message: "测试都过了", workflows: nil))
      first.handle("ask", .permissionRequest(tool: "Bash", input: bash, agentId: nil))
      first.signal("back", .agentMarker(.exit(code: 0)))
      first.saveNow()
      let saved = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""

      // The next run: every session tracked as saved (not started), a save before any reattach keeps the file whole.
      clock += 60_000
      posted = []
      let next = checkStore({ clock }, posted: { posted.append($0) })
      // DispatchHub's reports and 自动化's runners: what a reattach puts back must not reach them.
      var heard: [String] = []
      next.onChange = { id, _, _, _ in heard.append("change \(id)") }
      next.listen { id, _, _ in heard.append("listen \(id)") }
      var reportedFinish: [String] = []
      next.finishReported = { id, _ in
        reportedFinish.append(id)
        return false
      }
      next.keep(in: file)
      for id in ids { next.track(id, state: notStarted(), fallback: "") }
      next.saveNow()
      let untouched = (try? String(contentsOfFile: file, encoding: .utf8)) == saved
      for id in ["run", "done", "ask", "back"] { next.signal(id, .reattached(exited: false)) }
      next.signal("gone", .reattached(exited: true))
      next.signal("fresh", .launch)
      check(
        "a reattached agent shows the status it had: 运行中 with its tool, 有新回复, 等你处理, back in the shell",
        next.state("run")?.status == .running && next.live("run").action == "运行 pnpm lint"
          && next.state("done")?.status == .doneUnread && next.live("done").glyph == first.live("done").glyph
          && next.state("ask")?.status == .needsYou && next.live("ask").glyph == .waiting
          && next.state("back")?.phase == .exited && next.live("back").glyph == .exited,
        ids.map { "\($0) \(next.state($0)?.status.rawValue ?? "nil")/\(next.state($0)?.phase?.rawValue ?? "nil")" }
          .joined(separator: ", "))
      check(
        "what the daemon saw end is 已退出 and a new launch starts over, whatever was saved",
        next.state("gone")?.status == .exited && next.state("fresh")?.status == .idle
          && next.state("fresh")?.phase == .starting,
        "gone \(next.state("gone")?.status.rawValue ?? "nil"), fresh \(next.state("fresh")?.status.rawValue ?? "nil")")
      // A dispatched child put back as 出错 or back in the shell would be reported again (Dispatch.childEvent).
      let wouldReport = Dispatch.childEvent(
        prev: ChildView(status: .idle, exited: false, finishedAt: nil),
        next: ChildView(status: .exited, exited: true, finishedAt: nil))
      // What the reattach put back (the four live agents), not the later changes of the other two.
      let restored: Set<Substring> = ["run", "done", "ask", "back"]
      let restoredHeard = heard.filter { restored.contains($0.split(separator: " ").last ?? "") }
      check(
        "a status put back reaches no dispatcher report or runner (a relaunch with a finished child reports nothing)",
        restoredHeard.isEmpty && reportedFinish.isEmpty && wouldReport == .exited,
        "heard \(heard), finish reported \(reportedFinish), childEvent without the skip \(String(describing: wouldReport))"
      )
      check(
        "putting a status back notifies nothing; the Dock badge counts it",
        posted.isEmpty && next.badge == 2 && untouched && saved.contains("\"run\""),
        "posted \(posted), badge \(next.badge), file kept before the reattach \(untouched)")
      next.forget("done")
      next.saveNow()
      let after = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
      check(
        "the file keeps only sessions still open whose agent is up",
        after.contains("\"run\"") && !after.contains("\"done\"") && !after.contains("\"gone\"")
          && !after.contains("\"fresh\""), after)
      return results
    }

    // MARK: An API error read from the screen (ROADMAP N6 G3)

    private static func screenErrors() -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      var clock = 3_000_000.0
      var posted: [StatusNotification] = []
      var screens: [String: String] = [:]
      let store = checkStore({ clock }, posted: { posted.append($0) })
      store.readScreen = { screens[$0] ?? "" }
      func running(_ kind: AgentKind) -> SessionState {
        var state = SessionState(
          kind: kind, now: clock, options: .init(status: .running, lastActivityAt: clock, phase: .ready))
        state.turnStartedAt = clock
        return state
      }
      // The screens measured with a mock API answering 400 (Claude 2.1.348, Codex 0.167.0).
      let rule = String(repeating: "─", count: 40)
      let claudeError =
        "❯ Reply with only the word OK.\n\n∷ API Error: 400 Mock failure for the lab\n\n"
        + "\(rule)\n❯ \n\(rule)\n  lab"
      let claudeFine = "❯ Reply with only the word OK.\n\n⏺ OK\n\n\(rule)\n❯ \n\(rule)"
      let codexError =
        "› Reply with only the word OK.\n\n\n■ {\"error\":{\"message\":\"Mock failure\"}}\n\n\n"
        + "› Ask Codex to do anything\n\n  gpt"
      let codexEsc =
        "› go\n\n■ Conversation interrupted - tell the model what to do differently.\n\n› Ask Codex to do anything"
      for (id, kind, screen) in [
        ("claude-err", AgentKind.agent(.claude), claudeError), ("claude-ok", .agent(.claude), claudeFine),
        ("codex-err", .agent(.codex), codexError), ("codex-esc", .agent(.codex), codexEsc),
      ] {
        store.track(id, state: running(kind), fallback: "")
        screens[id] = screen
      }
      // No Stop: the idle title, then the self-heal's tick.
      for id in ["claude-err", "claude-ok"] { store.signal(id, .title("✳ Claude Code")) }
      for id in ["codex-err", "codex-esc"] { store.signal(id, .title("repo")) }
      clock += 7_000
      store.tick()
      check(
        "a turn that ended on an API error with no hook to say so is 出错 with the error as its line",
        store.state("claude-err")?.status == .error
          && store.live("claude-err").action == "API Error: 400 Mock failure for the lab"
          && store.state("codex-err")?.status == .error && store.live("codex-err").action.hasPrefix("{\"error\"")
          && posted.contains { $0.tag == "claude-err" } && posted.contains { $0.tag == "codex-err" },
        "claude \(store.state("claude-err")?.status.rawValue ?? "nil") \(quoted(store.live("claude-err").action)), "
          + "codex \(store.state("codex-err")?.status.rawValue ?? "nil") \(quoted(store.live("codex-err").action)), "
          + "posted \(posted.map(\.tag))")
      check(
        "a normal end and Codex's Esc stay a normal end",
        store.state("claude-ok")?.status != .error && store.state("codex-esc")?.status != .error,
        "claude-ok \(store.state("claude-ok")?.status.rawValue ?? "nil"), "
          + "codex-esc \(store.state("codex-esc")?.status.rawValue ?? "nil")")
      // A Stop hook ends the turn: an error line left over in the scrollback does not count.
      store.track("hooked", state: running(.agent(.claude)), fallback: "")
      screens["hooked"] = claudeError
      store.handle("hooked", .stop(message: "done", workflows: nil))
      check(
        "a turn its Stop hook ended is the hook's to say",
        store.state("hooked")?.status == .doneUnread, store.state("hooked")?.status.rawValue ?? "nil")
      // Codex's plan limit ends in 出错 now; it is still a stop like a limit (恢复后发送“继续”).
      let view = StopView(
        kind: .agent(.codex), status: store.state("codex-err")!.status, phase: .ready,
        finishedAt: store.state("codex-err")!.finishedAt, turnStartedAt: store.state("codex-err")!.turnStartedAt)
      check(
        "Codex stopped by an error on screen still counts as stopped like a limit",
        LimitResume.stoppedLikeLimit(view, failure: nil), "\(view)")
      return results
    }

    // MARK: The main window

    private static func window() async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard let main = StatusPreview.window,
        let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
      else { return [Result(check: "main window", pass: false, detail: "no main window or status attached")] }
      let status = main.status
      let tabs = main.tabs
      func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
      func shown() -> String { main.selectedTab.wrappedValue }

      let label = NSApp.dockTile.badgeLabel ?? ""
      check(
        "the Dock badge counts the preview's sessions that need you",
        label == "4" && status.badge == 4, "badge label \(quoted(label)), count \(status.badge)")

      await settle()
      let drawn = StatusPreview.drawn
      status.handle("middleware", .toolStart(tool: "Grep", input: ["pattern": .string("verifySession")], agentId: nil))
      await settle()
      let changed = StatusPreview.drawn.filter { drawn[$0.key] != $0.value }.keys.sorted()
      check(
        "an agent event redraws only that session's row",
        changed == ["row:middleware"] && status.live("middleware").action == "搜索 'verifySession'",
        "redrawn \(changed), action \(quoted(status.live("middleware").action))")
      let tabDrawn = StatusPreview.drawn
      status.handle("review", .promptSubmit(prompt: "再看一遍"))
      await settle()
      let tabChanged = StatusPreview.drawn.filter { tabDrawn[$0.key] != $0.value }.keys.sorted()
      check(
        "a tab's status change redraws only that tab",
        tabChanged == ["tab:review"] && status.live("review").glyph == .running,
        "redrawn \(tabChanged), glyph \(status.live("review").glyph)")
      status.handle("review", .stop(message: "3 条建议", workflows: nil))

      main.selectedTab.wrappedValue = "cookie"
      main.selection.wrappedValue = .session("cookie")
      await settle()
      let keys: [(name: String, press: () -> Void, expect: String)] = [
        ("⌃Tab", { press(window, 48, "\t", [.control]) }, "review"),
        ("⌃Tab", { press(window, 48, "\t", [.control]) }, "auth-tests"),
        ("⌃Tab wraps", { press(window, 48, "\t", [.control]) }, "cookie"),
        ("⌃⇧Tab wraps", { press(window, 48, "\u{19}", [.control, .shift]) }, "auth-tests"),
        ("⇧⌘[", { press(window, 33, "{", [.command, .shift]) }, "review"),
        ("⇧⌘]", { press(window, 30, "}", [.command, .shift]) }, "auth-tests"),
        ("⌘2", { press(window, 19, "2", [.command]) }, "login-tests"),
        ("⌘5", { press(window, 23, "5", [.command]) }, "tabs"),
        ("⌘9 past the last row does nothing", { press(window, 25, "9", [.command]) }, "tabs"),
        ("⌘1", { press(window, 18, "1", [.command]) }, "cookie"),
      ]
      for key in keys {
        key.press()
        await settle()
        check("\(key.name) shows \(key.expect)", shown() == key.expect, "shown \(shown())")
      }

      tabs.collapsed = ["acme-web"]
      await settle()
      press(window, 18, "1", [.command])
      await settle()
      check("⌘1 with acme-web folded is terminal-reborn's first row", shown() == "tabs", "shown \(shown())")
      tabs.collapsed = []

      main.selectedTab.wrappedValue = "review"
      main.selection.wrappedValue = .session("review")
      await settle()
      let badgeBefore = status.badge
      // Unread unless the window was focused while it was shown.
      let counted = status.state("review").map { StatusRules.needsAttention($0.status) } ?? false
      let badgeAfter = badgeBefore - (counted ? 1 : 0)
      press(window, 13, "w", [.command])
      await settle()
      check(
        "⌘W closes a finished tab at once; the next tab is shown and the badge drops",
        tabs.closed.contains("review") && tabs.pendingClose.isEmpty && shown() == "auth-tests"
          && status.badge == badgeAfter && NSApp.dockTile.badgeLabel == StatusRules.badgeLabel(badgeAfter),
        "closed \(tabs.closed.sorted()), shown \(shown()), badge \(badgeBefore) → \(status.badge)")
      press(window, 13, "w", [.command])
      await settle()
      check(
        "⌘W on a tab waiting on you asks first",
        tabs.pendingClose == ["auth-tests"] && !tabs.closed.contains("auth-tests") && shown() == "auth-tests",
        "pending \(tabs.pendingClose), closed \(tabs.closed.sorted())")
      if let next = tabs.close(tabs.pendingClose, selected: shown()) {
        main.selectedTab.wrappedValue = next
      }
      await settle()
      check(
        "confirmed, it closes and the previous tab is shown",
        tabs.closed.contains("auth-tests") && tabs.pendingClose.isEmpty && shown() == "cookie"
          && tabs.tabs(of: "cookie") == ["cookie"],
        "closed \(tabs.closed.sorted()), shown \(shown()), tabs \(tabs.tabs(of: "cookie"))")
      let cards = tabs.open(ShellState.preview.board).map(\.id)
      check(
        "closed sessions leave the overview's cards",
        cards == ["storage", "cookie", "middleware", "tabs", "login-tests", "sidebar"], "cards \(cards)")
      press(window, 48, "\t", [.control])
      await settle()
      check("⌃Tab with one tab left stays", shown() == "cookie", "shown \(shown())")

      // A notification click, as the notification centre's delegate passes it on, with the window sent to the back.
      window.orderBack(nil)
      NotificationClicks.shared.open("storage")
      await settle()
      let front = NSApp.orderedWindows.first === window
      check(
        "clicking a session's notification shows it and brings the window to the front",
        shown() == "storage" && main.selection.wrappedValue == .session("storage") && front,
        "shown \(shown()), selection \(String(describing: main.selection.wrappedValue)), front \(front)")
      NotificationClicks.shared.open("review")
      await settle()
      check("a closed session's notification changes nothing", shown() == "storage", "shown \(shown())")
      NotificationClicks.shared.open(StatusRules.overviewTag)
      await settle()
      check(
        "clicking a merged notification opens the overview", main.selection.wrappedValue == .overview,
        "selection \(String(describing: main.selection.wrappedValue))")

      // A finished session shown, for the ⌘W steps.
      main.selectedTab.wrappedValue = "sidebar"
      main.selection.wrappedValue = .session("sidebar")
      await settle()

      // ⌘W behind the open ⌘K palette, both through the application as typed keys go.
      appKey(window, 40, "k", [.command])
      await settle()
      let paletteOpen = NotificationClicks.shared.overlays?.palette == true
      let closedBefore = tabs.closed
      appKey(window, 13, "w", [.command])
      await settle()
      let behind = tabs.closed != closedBefore || !tabs.pendingClose.isEmpty
      NotificationClicks.shared.overlays?.palette = false
      tabs.pendingClose = []
      await settle()
      check(
        "⌘W while ⌘K is open closes no session", paletteOpen && !behind && window.isVisible,
        "palette open \(paletteOpen), closed \(tabs.closed.sorted()), pending \(tabs.pendingClose), "
          + "window visible \(window.isVisible)")
      appKey(window, 13, "w", [.command])
      await settle()
      check(
        "⌘W typed (menus included) closes the finished session, not the window",
        tabs.closed.contains("sidebar") && window.isVisible,
        "closed \(tabs.closed.sorted()), window visible \(window.isVisible)")

      // The main window closed, then a notification clicked: the window comes back on that session.
      window.performClose(nil)
      await settle()
      let closedWindow = !window.isVisible
      NotificationClicks.shared.open("storage")
      try? await Task.sleep(for: .milliseconds(1500))
      let reopened = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
      let now = StatusPreview.window
      check(
        "with the main window closed, a notification click opens it on its session",
        closedWindow && reopened != nil && now?.selectedTab.wrappedValue == "storage",
        "closed \(closedWindow), reopened \(reopened != nil), shown \(now?.selectedTab.wrappedValue ?? "nil")")
      return results
    }

    /// A key routed as NSApplication routes a typed one for the key window: the window's key equivalents, then the
    /// main menu's, then the focused view (the app need not be active, which NSApp.sendEvent would need).
    private static func appKey(
      _ window: NSWindow, _ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard
          let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code)
        else { continue }
        if type == .keyDown, window.performKeyEquivalent(with: event) { continue }
        if type == .keyDown, NSApp.mainMenu?.performKeyEquivalent(with: event) == true { continue }
        window.sendEvent(event)
      }
    }

    private static func press(
      _ window: NSWindow, _ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) {
          // As NSApplication.sendEvent does for the key window: key equivalents first, then the responder chain.
          if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
      }
    }

    private static func quoted(_ text: String) -> String { "\"\(text)\"" }
  }
#endif
