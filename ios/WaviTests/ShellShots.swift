// The app's shell on iOS 26 (PRD F22 v1.372, Figma B1 `2638:3`, B2 `2638:217`, B4 `2639:1409`, F1 `2650:2421`, F2
// `2650:2551`): the tabs with the session list and the accessory over the tab bar, the list without the Mac, search, and
// settings, dark and light. The repo has no stand-in Mac, so this test is the host (a written cache under an AppModel staged
// as connected). `test-results/shell/` when the shell names WAVI_SHOT_DIR, the simulator's temporary folder otherwise, the
// paths in the test log. Menus and sheets are system surfaces in their own windows that a window capture does not contain:
// they are looked at in the simulator.
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Wavi

private let pairing = Pairing(device: "settings-shot", secret: WaviCrypto.b64u(Data(repeating: 7, count: 32)),
  macName: "MacBook Pro", urls: ["ws://127.0.0.1:9"])

private let now = Date().timeIntervalSince1970 * 1000
private let minute: Double = 60_000

private func session(_ id: String, _ title: String, _ status: SessionStatus, project: String = "p1", branch: String, activity: Double,
  since: Double? = nil, action: String? = nil, agent: String = "claude") -> RemoteSession {
  RemoteSession(id: id, projectId: project, title: title, agent: agent, status: status, action: action, since: since,
    activity: activity, branch: branch, reply: nil, ship: nil, shipNotice: nil)
}

private let sessions = RemoteSessionList(
  projects: [RemoteProject(id: "p1", name: "terminal-reborn"), RemoteProject(id: "p2", name: "wavi-site")],
  sessions: [
    session("s1", "Cookie 会话迁移", .needsYou, branch: "auth-fix", activity: now - 48_000, since: now - 48_000,
      action: "等你确认：npm test -- src/auth"),
    session("s2", "补 auth 的测试", .needsYou, branch: "auth-tests", activity: now - 2 * minute, since: now - 2 * minute,
      action: "等你回答：重试用哪种策略？", agent: "codex"),
    session("s3", "前端和审阅分工", .running, branch: "dispatch-board", activity: now - 6 * minute, action: "编辑 src/renderer/board.tsx"),
    session("s4", "新建会话面板", .doneUnread, branch: "new-session-sheet", activity: now - 12 * minute, action: "做完了 · 改了 4 个文件 +38 −12"),
    session("s5", "合并预检", .running, branch: "merge-precheck", activity: now - 4 * minute, action: "运行 npm test -- src/git", agent: "gemini"),
    session("s6", "发版脚本", .error, project: "p2", branch: "release", activity: now - 60 * minute, action: "API 报错：overloaded_error", agent: "opencode"),
    session("s7", "第二版首页", .idle, project: "p2", branch: "main", activity: now - 3 * 60 * minute, agent: "cursor")
  ])

private let prompts = [
  RemotePrompt(kind: "permission", id: "p1", sessionId: "s1", createdAt: now - 48_000, answerable: true, tool: "Bash",
    input: ["command": .string("npm test -- src/auth")]),
  RemotePrompt(kind: "question", id: "p2", sessionId: "s2", createdAt: now - 2 * minute, answerable: true)
]

private let board = GitHubBoard(gh: "ready", projects: [
  GitHubBoard.Project(project: "p1", board: BoardProject(state: "ready", repo: GitHubRepo(host: "github.com", owner: "jacoy", name: "terminal-reborn"),
    issues: [BoardItem(kind: "issue", number: 142, title: "refresh 失败后会话掉线", author: "jacoy", labels: ["bug"], comments: 2, updatedAt: now - 3 * 86_400_000)],
    prs: nil, message: nil))
])

/// F7's switches as the Figma frame sets them.
private let automationSwitches = MacSwitches(switches: [
  "dispatch.tools": true, "dispatch.autoApprove": false, "schedules.paused": false, "schedules.whileClosed": true,
  "pr.writeOnOpen": true, "pr.evidence": true, "archive.afterMerge": false, "power.keepAwake": true, "alerts.usage": true,
], portBase: 3000)

/// F10: Claude's three windows, Codex's two, one past 90 %.
private let usageList: RemoteSessionList = {
  var list = sessions
  let hour: Double = 3_600_000
  list.usage = [
    RemoteVendorUsage(vendor: "claude", plan: "Max", windows: [
      .init(minutes: 300, scope: nil, percent: 38, resetsAt: now + 3 * hour),
      .init(minutes: 10080, scope: nil, percent: 61, resetsAt: now + 50 * hour),
      .init(minutes: 10080, scope: "Sonnet", percent: 12, resetsAt: now + 50 * hour),
    ]),
    RemoteVendorUsage(vendor: "codex", plan: "Plus", windows: [
      .init(minutes: 300, scope: nil, percent: 94, resetsAt: now + hour),
      .init(minutes: 10080, scope: nil, percent: 22, resetsAt: now + 100 * hour),
    ]),
  ]
  return list
}()

/// F12 / F13: terminal-reborn claims with Claude (two today), wavi-site with Codex, acme-web off, notes not on GitHub.
private let issueProjects = [
  RemoteProject(id: "p1", name: "terminal-reborn"), RemoteProject(id: "p2", name: "wavi-site"),
  RemoteProject(id: "p3", name: "acme-web"), RemoteProject(id: "p4", name: "notes"),
]

private let issueRules = RemoteIssueRules(
  settings: IssueWatchBounds(intervalMinutes: 5, concurrent: 2, daily: 10),
  agents: [.init(agent: "claude", gui: true, cli: true), .init(agent: "codex", gui: true, cli: true), .init(agent: "gemini", gui: true, cli: false)],
  projects: [
    RemoteIssueProject(project: "p1", draft: IssueWatchDraft(enabled: true, mode: "members", label: "wavi", agent: "claude", ui: "gui", accept: "npm test"),
      github: "ok", repo: "meloer101/terminal-reborn", today: 2, full: false,
      permissions: [.init(value: "ask", label: "询问"), .init(value: "auto", label: "自动")]),
    RemoteIssueProject(project: "p2", draft: IssueWatchDraft(enabled: true, mode: "all", label: "wavi", agent: "codex", ui: "cli"),
      github: "ok", repo: "meloer101/wavi-site", today: 0, full: false, permissions: [.init(label: "默认")]),
    RemoteIssueProject(project: "p3", draft: IssueWatchDraft(enabled: false, mode: "members", label: "wavi", agent: "claude", ui: "cli"),
      github: "unknown", today: 0, full: false, permissions: [.init(label: "默认")]),
    RemoteIssueProject(project: "p4", draft: IssueWatchDraft(enabled: false, mode: "members", label: "wavi", agent: "claude", ui: "cli"),
      github: "not-github", today: 0, full: false, permissions: [.init(label: "默认")]),
  ])

/// C5″: a GUI session with its three settings, a linked issue and its context.
private let infoSession: RemoteSession = {
  var session = sessions.sessions[0]
  session.settings = SessionSettings(items: [
    .init(kind: "model", current: "opus", values: [.init(value: "opus", label: "Opus 5.5")]),
    .init(kind: "effort", current: "high", values: [.init(value: "high", label: "高")]),
    .init(kind: "permission", current: "auto", values: [.init(value: "auto", label: "自动")]),
  ], locked: nil, readOnly: nil)
  session.github = GitHubLink(repo: "github.com/meloer101/terminal-reborn", kind: "issue", number: 142)
  session.context = RemoteContext(percent: 86, usedTokens: 172_000, windowTokens: 200_000, markPercent: 92, high: true)
  return session
}()

/// F4, F8, F9: two exact, one estimated, one missing.
private let agentInfos = [
  RemoteAgentInfo(agent: "claude", installed: true, version: "2.1.347", precise: true, install: "npm install -g @anthropic-ai/claude-code"),
  RemoteAgentInfo(agent: "codex", installed: true, version: "0.167.0", precise: true, install: "npm install -g @openai/codex"),
  RemoteAgentInfo(agent: "gemini", installed: true, version: "0.9.0", precise: false, upgrade: "0.12.0", install: "npm install -g @google/gemini-cli"),
  RemoteAgentInfo(agent: "kiro", installed: false, install: "curl -fsSL https://cli.kiro.dev/install | bash"),
]

/// F5: Claude's file, Codex and Pi sharing one not written yet, Gemini's.
private let instructionFiles = [
  RemoteInstructionFile(path: "~/.claude/CLAUDE.md", exists: true, agents: ["claude"]),
  RemoteInstructionFile(path: "~/.codex/AGENTS.md", exists: false, agents: ["codex", "pi"]),
  RemoteInstructionFile(path: "~/.gemini/GEMINI.md", exists: true, agents: ["gemini"]),
]

private let instructionText = InstructionFileText(path: "~/.claude/CLAUDE.md", exists: true, text: """
  # 与我协作的全局约定

  ## 沟通方式
  - 默认使用中文回复。我明确要求时才改用英文。
  - 代码、标识符、代码注释、commit message 沿用所在项目的既有语言和风格。
  - 不使用比喻、类比、拟人等修辞，除非我要求用它们来讲解。

  ## 汇报结果
  - 状态只用这 10 个词：已完成、部分完成、未开始、进行中、已验证、未验证、失败、跳过、阻塞、未确认。
  """)

private struct Host<Content: View>: View {
  @ViewBuilder let content: Content
  var body: some View { NavigationStack { content } }
}

@MainActor private func model(connected: Bool) async -> AppModel {
  let cache = PhoneCache(root: FileManager.default.temporaryDirectory.appendingPathComponent("wavi-shell-shots", isDirectory: true))
  cache.saveSessions(sessions, heardAt: now - 12 * minute, scope: PhoneCache.scope(pairing))
  await cache.flush()
  let model = AppModel(pairing: pairing, cache: cache, connects: false)
  if connected { model.stageForShots(link: .open(url: "ws://100.101.2.3:7429"), prompts: prompts) }
  return model
}

private func shotFolder() -> URL {
  let fallback = FileManager.default.temporaryDirectory
  guard let wanted = ProcessInfo.processInfo.environment["WAVI_SHOT_DIR"], !wanted.isEmpty else { return fallback }
  let url = URL(fileURLWithPath: wanted, isDirectory: true)
  return (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)) == nil ? fallback : url
}

/// `scrollTo`: how far the page is scrolled before the frame is taken (a scroll view in the hierarchy).
@MainActor
private func shot<V: View>(_ view: V, _ style: UIUserInterfaceStyle, named name: String, scrolled: Bool = false, connected: Bool = true) async throws {
  let size = CGSize(width: 402, height: 874)
  let model = await model(connected: connected)
  guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
    Issue.record("\(name): no window scene to draw in")
    return
  }
  let window = UIWindow(windowScene: scene)
  window.frame = CGRect(origin: .zero, size: size)
  window.overrideUserInterfaceStyle = style
  let host = UIHostingController(rootView: view.environment(model))
  host.view.backgroundColor = .clear
  window.rootViewController = host
  window.makeKeyAndVisible()
  try await Task.sleep(for: .milliseconds(600))
  if scrolled, let scroll = firstScrollView(in: host.view) {
    scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)), animated: false)
    try await Task.sleep(for: .milliseconds(300))
  }
  host.view.layoutIfNeeded()
  let image = UIGraphicsImageRenderer(size: size).image { _ in
    window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
  }
  let path = shotFolder().appendingPathComponent("\(name).png")
  try image.pngData()?.write(to: path)
  print("SHOT \(name): \(path.path) \(Int(size.width))x\(Int(size.height))")
  window.isHidden = true
}

private func firstScrollView(in view: UIView) -> UIScrollView? {
  if let scroll = view as? UIScrollView, scroll.contentSize.height > 0 { return scroll }
  for sub in view.subviews { if let found = firstScrollView(in: sub) { return found } }
  return nil
}

/// 搜索 · 已归档's rows, as the Mac answers `archived`.
private let archived = [
  RemoteArchived(worktree: "w1", title: "auth 中间件重构", project: "terminal-reborn", branch: "jacoy/auth-middleware", at: 0),
  RemoteArchived(worktree: "w2", title: "oauth 回调修复", project: "terminal-reborn", branch: "jacoy/oauth-retry", at: 0),
]

/// C6's call: a test run with its output.
private let testRun = ChatItem(kind: "tool", id: "t1", at: now - 60_000, name: "Bash", arg: "npm test -- src/auth", state: "ok",
  output: """
  > wavi@0.9.0 test
  > vitest run src/auth

   ✓ refresh.test.ts (5)
     ✓ retries with backoff
     ✓ refreshes token after 401
     ✓ gives up after 5 tries
   ✓ session.test.ts (12)

   Test Files  2 passed (2)
        Tests  17 passed (17)
     Duration  1.84s
  """, exit: 0)

/// C7's file.
private let refreshFile = RemoteFilePreview(kind: "text", text: """
import { backoff } from "./backoff";

export const policy = backoff({
  attempts: 5,
  factor: 2,
  initialDelay: 1000,
});

export async function refresh(s) {
  for (const delay of policy) {
    const res = await fetchToken(s);
    if (res.ok) return res.token;
    if (res.status === 401) {
      await s.reauth();
    }
    await sleep(delay);
  }
  throw new RefreshFailed(s.id);
}
""")

/// D2's four changed files and the first one's diff.
private let diffFiles = ["src/auth/refresh.ts", "src/auth/backoff.ts", "src/auth/refresh.test.ts", "README.md"].map {
  DiffFile(path: $0, scope: "uncommitted", oldPath: nil, untracked: false)
}
private let refreshDiff = """
@@ -1,8 +1,10 @@
 import { backoff } from "./backoff";
 
 export const policy = backoff({
-  attempts: 1,
+  attempts: 5,
+  factor: 2,
+  initialDelay: 1000,
 });
"""

/// C8, C10, C11: the three sheets over a session page.
private struct SheetHost: View {
  let prompt: RemotePrompt
  @State private var shown = true

  var body: some View {
    Color.bgApp.ignoresSafeArea().sheet(isPresented: $shown) {
      switch prompt.kind {
      case "permission": PermissionAsk(prompt: prompt, error: .constant(nil), close: {})
      case "plan": PlanAsk(prompt: prompt, error: .constant(nil), close: {})
      default: QuestionAsk(prompt: prompt, error: .constant(nil), close: {})
      }
    }
  }
}

private let askPermission = RemotePrompt(kind: "permission", id: "s1:p1", sessionId: "s1", createdAt: now - 48_000, answerable: true,
  tool: "Bash", input: ["command": .string("npm test -- src/auth"), "description": .string("跑 auth 目录的测试，看重试逻辑有没有改对")],
  canAllowAlways: true, allowAlways: AllowAlwaysScope(scope: "project", rules: [PermissionRule(tool: "Bash", content: "npm test:*")]))
private let askQuestion = RemotePrompt(kind: "question", id: "s1:q1", sessionId: "s1", createdAt: now - 48_000, answerable: true,
  questions: [
    AgentQuestion(question: "重试用哪种策略？", multiSelect: false, options: [
      QuestionOption(label: "指数退避", description: "每次间隔翻倍，最多 5 次"),
      QuestionOption(label: "固定间隔", description: "每 2 秒一次，最多 5 次"),
      QuestionOption(label: "不重试", description: "失败后直接让用户重新登录"),
    ]),
    AgentQuestion(question: "要不要补测试？", multiSelect: false, options: [QuestionOption(label: "要", description: nil), QuestionOption(label: "不要", description: nil)]),
  ])
private let askPlan = RemotePrompt(kind: "plan", id: "s1:pl1", sessionId: "s1", createdAt: now - 48_000, answerable: true,
  plan: "## 改 refresh 的重试\n\n1. 找到 refresh 失败没有重试的原因\n2. 把重试改成指数退避，最多 5 次\n3. 401 之后先刷新 token 再重试\n4. 补一条测试覆盖这个路径")

@Suite @MainActor struct ShellShots {
  /// C6 工具详情, C7 文件预览, and the C8 / C10 / C11 sheets; dark and light.
  @Test func detailsAndSheets() async throws {
    for (style, name) in [(UIUserInterfaceStyle.dark, "dark"), (.light, "light")] {
      try await shot(Host { ToolView(session: "s1", item: "t1", fixture: testRun) }, style, named: "tool-\(name)")
      try await shot(Host { FileView(session: "s1", path: "src/auth/refresh.ts", line: nil, fixture: refreshFile) }, style, named: "file-\(name)")
      try await shot(Host { FileDiffView(session: "s1", files: diffFiles, index: 0, fixture: refreshDiff) }, style, named: "diff-\(name)")
      try await shot(SheetHost(prompt: askPermission), style, named: "ask-permission-\(name)")
      try await shot(SheetHost(prompt: askQuestion), style, named: "ask-question-\(name)")
      try await shot(SheetHost(prompt: askPlan), style, named: "ask-plan-\(name)")
    }
  }


  /// B1 with the accessory (RootView itself), B2 without the Mac, B4 with a query, F1 and F2, A1 and A2; dark and light.
  @Test func tabsListSearchAndSettings() async throws {
    UserDefaults.standard.set("sessions", forKey: "start.tab")
    for (style, name) in [(UIUserInterfaceStyle.dark, "dark"), (.light, "light")] {
      try await shot(RootView(), style, named: "list-\(name)")
      try await shot(RootView(), style, named: "list-offline-\(name)", connected: false)
      UserDefaults.standard.set(false, forKey: RowActivity.key)
      try await shot(RootView(), style, named: "list-no-activity-\(name)")
      UserDefaults.standard.removeObject(forKey: RowActivity.key)
      try await shot(Host { SearchView(query: "auth", board: board, archived: archived) }, style, named: "search-\(name)")
      try await shot(Host { AppSettingsView() }, style, named: "settings-\(name)")
      try await shot(Host { AppIconSettingsView(choice: .constant(.sunset)) }, style, named: "settings-app-icon-\(name)")
      try await shot(Host { MacSettingsView() }, style, named: "settings-mac-\(name)")
      try await shot(Host { AutomationSettingsView(fixture: automationSwitches, watching: 2) }, style, named: "settings-automation-\(name)")
      try await shot(Host { IssueRulesView(fixture: issueRules, projects: issueProjects) }, style, named: "settings-issue-rules-\(name)")
      try await shot(Host { IssueProjectView(rules: IssueRulesModel(fixture: issueRules), project: "p1", name: "terminal-reborn") }, style,
        named: "settings-issue-project-\(name)")
      try await shot(Host { WorktreeSettingsView(fixture: automationSwitches) }, style, named: "settings-worktree-\(name)")
      try await shot(Host { UsageSettingsView(fixture: usageList, switches: automationSwitches) }, style, named: "settings-usage-\(name)")
      try await shot(Host { AgentsSettingsView(fixture: agentInfos) }, style, named: "settings-agents-\(name)")
      try await shot(Host { SessionInfoView(session: infoSession) }, style, named: "session-info-\(name)")
      try await shot(Host { FilesView(session: "s1", dir: "", branch: "auth-fix", fixture: [
        .init(name: ".github", dir: true), .init(name: "docs", dir: true), .init(name: "src", dir: true), .init(name: "tests", dir: true),
        .init(name: "package.json", dir: false), .init(name: "README.md", dir: false), .init(name: "tsconfig.json", dir: false),
      ]) }, style, named: "session-files-\(name)")
      try await shot(Host { AgentDetailView(info: agentInfos[0]) }, style, named: "settings-agent-\(name)")
      try await shot(Host { AgentDetailView(info: agentInfos[3]) }, style, named: "settings-agent-missing-\(name)")
      try await shot(Host { InstructionsSettingsView(fixture: instructionFiles) }, style, named: "settings-instructions-\(name)")
      try await shot(Host { InstructionEditorView(file: instructionFiles[0], fixture: instructionText) }, style,
        named: "settings-instruction-edit-\(name)")
      try await shot(PairView(offer: .constant(nil)), style, named: "pair-\(name)")
      try await shot(PairView(offer: .constant(nil), replacing: "MacBook Pro"), style, named: "pair-replacing-\(name)")
      try await shot(PairView(offer: .constant(nil), startTyping: true), style, named: "pair-code-\(name)")
    }
  }
}
