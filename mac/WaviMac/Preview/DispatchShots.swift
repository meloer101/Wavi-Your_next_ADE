// Debug builds only: `-WaviDispatchShots <dir>` with `-WaviDispatchCheck`: Figma 148's parts drawn off screen, light and
// dark, as `<frame>-light.png` / `<frame>-dark.png`. 148B–E are drawn from the check's live workspace at the step they
// show (the sheet with 作为 leader, the leader's row and header, its `wavi tell` on the row, an adopted child's header);
// 169A/B (the graph running, with a child's own session, and waiting) and 148G–I from Figma's own data through the same
// views (the notice, a report card, the members strip folded and open). 148A's project menu is an NSMenu, which cannot
// be drawn off screen.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviKit

  @MainActor
  final class DispatchShots {
    let dir: String?
    let environments: (AnyView) -> AnyView
    private(set) var made: [String] = []

    init(dir: String?, environments: @escaping (AnyView) -> AnyView) {
      self.dir = dir
      self.environments = environments
      if let dir { try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    }

    /// Draws `view` at `size` in both appearances; nothing without `-WaviDispatchShots`.
    func shoot(_ name: String, _ size: CGSize, _ view: AnyView) {
      guard let dir else { return }
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let root = environments(
          AnyView(
            view.frame(width: size.width, height: size.height, alignment: .topLeading)
              .background(Color(nsColor: .windowBackgroundColor))))
        if Self.write(root, size: size, appearance: appearance, to: "\(dir)/\(name)-\(suffix).png") {
          made.append("\(name)-\(suffix)")
        }
      }
    }

    private static func write(_ view: AnyView, size: CGSize, appearance: NSAppearance.Name, to path: String) -> Bool {
      let host = NSHostingView(rootView: view)
      let window = NSWindow(
        contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: appearance)
      window.contentView = host
      window.orderBack(nil)
      host.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.8))
      defer { window.close() }
      guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
      host.cacheDisplay(in: host.bounds, to: rep)
      guard let png = rep.representation(using: .png, properties: [:]) else { return false }
      return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    // MARK: - 169A/B and 148G–I from Figma's data

    func figmaParts(hub: DispatchHub, heldUnder: String) {
      let now = Date().timeIntervalSince1970 * 1000
      let minute = 60_000.0
      func child(
        _ id: String, _ agent: CliAgent, _ title: String, _ status: WaviKit.SessionStatus, model: String?,
        since: Double, finished: Double? = nil, action: String? = nil, by: String = "lead"
      ) -> DispatchChild {
        DispatchChild(
          id: id, agent: agent, title: title, status: status, exited: false, startedAt: now - since * minute,
          lastActivityAt: now - since * minute, finishedAt: finished.map { now - $0 * minute },
          turnStartedAt: now - since * minute, statusSince: now - since * minute, currentAction: action, model: model,
          dispatchedBy: by)
      }
      let kids = [
        child(
          "safari", .claude, "补 Safari 下的登录态测试", .needsYou, model: "Opus 5.5", since: 6, action: "等你确认：运行 pnpm lint"),
        child(
          "cookie", .codex, "刷新接口改读 cookie", .running, model: "GPT-5.5", since: 4, action: "编辑 server/auth/refresh.ts"),
        child("readme", .gemini, "更新 README 的认证一节", .doneUnread, model: "Gemini 3 Pro", since: 4, finished: 2),
        child("login", .gemini, "登录接口测试", .running, model: nil, since: 4),
      ]
      let root = "/Users/jacob/code/acme-web"
      func plan(_ agent: CliAgent, _ title: String, _ model: String) -> PendingStart.Plan {
        Dispatch.planChild(
          item: PendingStart.Item(agent: agent, task: title, title: title, model: model, base: .head, gui: false),
          root: root, base: "main", from: root, prefix: "jacoy", branches: [],
          worktreesDir: "/Users/jacob/.tr/worktrees/acme-web", takenFolders: [], prepare: false, random: { 0.5 })
      }
      let confirms: [PendingStart] = [
        .start(
          .init(callId: "c1", parentId: "lead", childId: "new1"), base: "main", uncommitted: false,
          plan: plan(.claude, "补 Safari 下的登录态测试", "Opus 5.5")),
        .start(
          .init(callId: "c2", parentId: "lead", childId: "new2"), base: "main", uncommitted: false,
          plan: plan(.codex, "刷新接口改读 cookie", "GPT-5.5")),
        .adopt(
          .init(callId: "c3", parentId: "lead", childId: "login"), agent: .gemini, title: "登录接口测试", branch: "main",
          task: "跑登录接口测试"),
      ]
      let pending = DispatchGui.view(
        DispatchViewInput(ids: ["new1", "new2", "login"], sessions: kids, confirms: confirms))
      let changes = ["safari": "+84 −3 · 2 个文件", "cookie": "+22 −14 · 1 个文件", "readme": "+12 −5 · 1 个文件"]
      // 169A: the session `cookie` dispatched in turn hangs under it.
      let review = child(
        "review", .claude, "审阅 cookie 改动", .running, model: "Opus 5.5", since: 0.7,
        action: "读取 server/auth/refresh.ts", by: "cookie")
      let running = DispatchGui.view(
        DispatchViewInput(
          ids: ["safari", "cookie", "readme"], sessions: kids + [review], confirms: [], changes: changes))
      let reported = DispatchGui.view(
        DispatchViewInput(
          ids: ["safari", "cookie", "readme"], sessions: kids, confirms: [], changes: changes, reported: ["readme"]))
      let started = Dispatch.noticeText(
        .started,
        children: [
          StartedChild(id: "safari", agent: .claude, title: "补 Safari 下的登录态测试", branch: "jacoy/safari"),
          StartedChild(id: "cookie", agent: .codex, title: "刷新接口改读 cookie", branch: "jacoy/cookie"),
          StartedChild(id: "readme", agent: .gemini, title: "更新 README 的认证一节", branch: "jacoy/readme-auth"),
        ], notAdopted: [], notStarted: [], lang: .zh)
      let notice = DispatchGui.parseNotice(started)
      // A real report text, read back as the chat reads it.
      let text = Dispatch.reportText(
        [
          ChildReport(
            childId: "readme", title: "更新 README 的认证一节", agent: .gemini, event: .report, branch: "jacoy/readme-auth",
            model: nil, changes: "+12 −5 · 1 个文件", checks: "检查通过", conflicts: nil,
            message: "README 的认证一节改成 cookie 会话：登录、刷新、登出三步各一段，删掉了 localStorage 的说明。没有改公开 API 的文档。",
            turn: nil)
        ], lang: .zh)
      let report = DispatchGui.parseReport(text)?.first
      func graph(_ view: DispatchView) -> DispatchGraphCard {
        DispatchGraphCard(
          model: DispatchGraphModel(
            view: view, dispatcherAgent: .claude, base: String(ui: "基于 main"),
            adoptedSince: view.waiting.contains { $0.isAdopt } ? ["login": now - 4 * minute] : [:], now: now))
      }
      shoot("169B-graph-pending", CGSize(width: 720, height: 300), AnyView(graph(pending).padding(20)))
      shoot(
        "169A-graph-running", CGSize(width: 720, height: 400),
        AnyView(
          VStack(alignment: .leading, spacing: 12) {
            if let notice { WaviMessageView(message: .notice(notice), at: now) }
            graph(running)
          }.padding(20)))
      shoot(
        "148H-report-strip", CGSize(width: 720, height: 260),
        AnyView(
          VStack(alignment: .leading, spacing: 16) {
            if let report { WaviMessageView(message: .report([report]), at: now) }
            DispatchCrewStrip(view: reported, now: now, open: .constant(false))
          }.padding(20)))
      shoot(
        "148I-strip-open", CGSize(width: 720, height: 240),
        AnyView(
          VStack(alignment: .leading, spacing: 8) {
            DispatchCrewStrip(view: reported, now: now, open: .constant(true), showGraph: {})
            HeldMessagesBar(session: heldUnder, titles: false)
          }.padding(20).environment(hub)))
    }
  }
#endif
