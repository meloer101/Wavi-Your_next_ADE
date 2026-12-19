// 看板 · GitHub (PRD F9 v1.184, Figma 77′B / 77′C / 77′F / 77G; src/renderer/overview/GitHubBoard.tsx, GitHubDetail.tsx,
// github-model.ts, github-store.ts): each project's open issues (left) and PRs (right) through the user's own gh
// (WaviCore GitHubBoardService, the app's one GhClient), a scope over all of them, and a row per item whose end is fixed
// columns — 检查 (PRs), 评论, 时间. A row opens the item's detail; a session already started on it takes the 评论 and
// 时间 slot, and clicking that enters it. Projects not on GitHub are folded at the bottom. Fetched on opening the page,
// on changing the scope and on 刷新; the service keeps answers a minute.
import AppKit
import Observation
import SwiftUI
import Synchronization
import WaviCore
import WaviKit

@MainActor
@Observable
final class GitHubBoardModel {
  struct Load {
    var loading = true
    var list: BoardList?
  }

  struct OpenItem: Identifiable, Hashable {
    let root: String
    let kind: GitHubItemKind
    let number: Int
    var id: String { "\(root)#\(kind.rawValue)#\(number)" }
  }

  var scope = BoardScope.all
  private(set) var byRoot: [String: Load] = [:]
  var open: OpenItem?
  private(set) var detail: BoardDetailResult?
  /// 交给 agent on a PR: its head is being fetched, or why that failed (GitHubDetail.tsx `handing`).
  var handing = Handing()

  struct Handing: Equatable {
    var busy = false
    var message: String?
  }
  /// Folded or open by the user, per project root; nil follows the default (folded when not on GitHub).
  var folded: [String: Bool] = [:]

  let isPreview: Bool
  @ObservationIgnored private var service: GitHubBoardService?
  /// The app's gh the page asks through (a row's click opens an item with it).
  @ObservationIgnored private(set) var gh: GhClient?
  @ObservationIgnored private let roots = Roots()

  /// The workspace's project roots, the only ones the service accepts.
  private final class Roots: Sendable {
    let set = Mutex<Set<String>>([])
  }

  nonisolated static var lang: Lang { AppLang.lang }

  init(preview: Bool) {
    isPreview = preview
    if preview { byRoot = GitHubBoardPreview.loads }
  }

  /// The service on the app's gh (its PATH, concurrency and rate-limit pause), made once.
  private func service(_ gh: GhClient) -> GitHubBoardService {
    if let service { return service }
    self.gh = gh
    let roots = roots
    let made = GitHubBoardService(
      gh: gh, runner: WorktreeGit.runner, lang: Self.lang,
      isProjectRoot: { root in
        let real = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        return roots.set.withLock { $0.contains(root) || $0.contains(real) }
      })
    service = made
    return made
  }

  /// Asks every project again (`refreshGitHub`); `force` skips the service's minute.
  func refresh(_ projects: [String], gh: GhClient, force: Bool) async {
    guard !isPreview else { return }
    roots.set.withLock { set in
      set = Set(projects.flatMap { [$0, URL(fileURLWithPath: $0).resolvingSymlinksInPath().path] })
    }
    let service = service(gh)
    let scope = scope
    for root in projects { byRoot[root, default: Load()].loading = true }
    byRoot = byRoot.filter { projects.contains($0.key) }
    await withTaskGroup(of: (String, BoardList).self) { group in
      for root in projects {
        group.addTask {
          let request: JSONValue = .object([
            "root": .string(root), "scope": .string(scope.rawValue), "force": .bool(force),
          ])
          return (root, await service.listBoard(request))
        }
      }
      for await (root, list) in group where self.scope == scope {
        byRoot[root] = Load(loading: false, list: list)
      }
    }
  }

  func openItem(_ item: OpenItem, gh: GhClient) async {
    open = item
    detail = nil
    handing = Handing()
    if isPreview {
      detail = GitHubBoardPreview.detail(item)
      return
    }
    let request: JSONValue = .object([
      "root": .string(item.root), "kind": .string(item.kind.rawValue), "number": .number(Double(item.number)),
    ])
    let result = await service(gh).boardDetail(request)
    if open == item { detail = result }
  }

  /// 交给 agent: the item's task, a PR's once its head is fetched (GitHubDetail.tsx `taskFor`); nil, with the reason in
  /// `handing`, when that failed.
  func handTask(_ detail: BoardDetail, item: OpenItem) async -> HandTask? {
    if let task = HandTask.of(detail, lang: Self.lang) { return task }
    guard !handing.busy else { return nil }
    handing = Handing(busy: true)
    let started: BoardPrStart
    if isPreview {
      started = .ok(startAt: "refs/remotes/origin/fix/safari-cookie", baseRef: "main", headRef: "fix/safari-cookie")
    } else if let gh {
      started = await service(gh).prStart(
        .object(["root": .string(item.root), "kind": .string("pr"), "number": .number(Double(item.number))]))
    } else {
      started = .failed(message: String(ui: "gh 不可用"))
    }
    guard open == item else { return nil }
    switch started {
    case .ok(let startAt, let baseRef, let headRef):
      handing = Handing()
      return .pr(detail, startAt: startAt, baseRef: baseRef, headRef: headRef, lang: Self.lang)
    case .failed(let message):
      handing = Handing(message: message)
      return nil
    }
  }

  /// gh is not usable: the page says so instead of the projects (77G); nil while any project got through to GitHub.
  var ghProblem: GhState? {
    for load in byRoot.values {
      if case .gh(let state)? = load.list, state == .missing || state == .signedOut { return state }
    }
    return nil
  }

  /// The session handling each item, keyed `host/owner/name#kind#number` in lower case: the latest one started on it
  /// whose worktree is not archived (`linkedSessions`).
  static func linkedSessions(_ file: WorkspaceFile) -> [String: PersistedSession] {
    let archived = Set(file.worktrees.filter { $0.archived != nil }.map(\.id))
    var out: [String: PersistedSession] = [:]
    for session in file.sessions {
      guard let link = session.github, !archived.contains(session.worktreeId) else { continue }
      let key = "\(link.repo.lowercased())#\(link.kind.rawValue)#\(link.number)"
      if let best = out[key], best.startedAt >= session.startedAt { continue }
      out[key] = session
    }
    return out
  }

  func offGitHub(_ root: String) -> Bool {
    if case .ready(.notGitHub)? = byRoot[root]?.list { return true }
    return false
  }
}

/// An issue row's 自动领取 words (GitHubBoard.tsx `ItemRow`, `LinkedSession`).
enum GitHubRows {
  /// The newest record for an issue (issue-watch/model.ts `recordFor`).
  static func record(_ records: [IssueRecord], repo: String, number: Int) -> IssueRecord? {
    records.first { $0.repo.lowercased() == repo.lowercased() && $0.number == number }
  }

  /// A claimed issue whose report waits says 待审阅 with 看板 · 进度's glyph for it, even once the session was looked at.
  static func glyph(_ live: SessionStatus, awaiting: Bool) -> SessionStatus { awaiting ? .done : live }

  /// `运行中 · 修 Safari 登录态`, `待审阅 · …`.
  static func linkedText(_ glyph: SessionStatus, awaiting: Bool, title: String) -> String {
    "\(awaiting ? String(ui: "待审阅") : glyph.word) · \(title)"
  }
}

/// `matchesFilter`: every word is in the title, the author or a label; `#12` or `12` matches the number's start.
enum GitHubFilter {
  static func matches(_ item: BoardItem, _ filter: String) -> Bool {
    let words = filter.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    return words.allSatisfy { word in
      let digits = word.hasPrefix("#") ? String(word.dropFirst()) : word
      if !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) {
        return String(item.number).hasPrefix(digits)
      }
      return item.title.lowercased().contains(word) || item.author.lowercased().contains(word)
        || item.labels.contains { $0.lowercased().contains(word) }
    }
  }
}

struct GitHubBoardPage: View {
  @Bindable var model: GitHubBoardModel
  let store: WorkspaceStore
  let filter: String
  let enterSession: (String) -> Void
  @Environment(WorktreeServices.self) private var services
  @Environment(Automation.self) private var automation
  @Environment(Overlays.self) private var overlays

  /// 自动领取's records (PRD F26): a claimed issue says 排队, or 待审阅 once its report waits.
  private var records: [IssueRecord] {
    model.isPreview ? GitHubBoardPreview.records : automation.issueWatch?.issues ?? []
  }

  private var projects: [(id: String, name: String, root: String)] {
    if model.isPreview { return GitHubBoardPreview.projects }
    return store.file.projects.map { ($0.id, $0.name, $0.rootPath) }
  }

  var body: some View {
    let projects = projects
    Group {
      if let problem = model.ghProblem {
        VStack(spacing: 12) {
          (problem == .missing
            ? Text("看 GitHub 需要 GitHub CLI：装好 gh 后在终端运行 gh auth login") : Text("gh 还没有登录：在终端运行 gh auth login"))
            .font(.system(size: 13))
            .multilineTextAlignment(.center)
          Button("重新检查") { refresh(force: true) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if projects.isEmpty {
        Text("还没有项目。").font(.system(size: 13)).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
              Picker(selection: $model.scope) {
                ForEach(GitHubBoard.scopes(GitHubBoardModel.lang), id: \.value) { scope in
                  Text(verbatim: scope.label).tag(scope.value)
                }
              } label: {
                Text("范围")
              }
              .pickerStyle(.segmented)
              .labelsHidden()
              .fixedSize()
              Spacer()
              Button {
                refresh(force: true)
              } label: {
                Label("刷新", systemImage: "arrow.clockwise")
              }
              .help(Text("刷新"))
            }
            ForEach(ordered(projects), id: \.id) { project in
              section(project)
            }
          }
          .padding(.horizontal, BoardTileStyle.margin)
          .padding(.top, 12)
          .padding(.bottom, 24)
        }
      }
    }
    .task(id: projects.map(\.root).joined(separator: "\n")) { refresh(force: false) }
    .onChange(of: model.scope) { refresh(force: false) }
    .sheet(item: $model.open) { item in
      GitHubDetailSheet(model: model, item: item) { task in
        // 交给 agent: the board's detail closes and 新建会话 opens on the item's project with its task.
        model.open = nil
        overlays.newSessionHand = task
        overlays.newSessionWorktree = nil
        overlays.newSession = true
      }
    }
  }

  private func refresh(force: Bool) {
    let roots = projects.map(\.root)
    let gh = services.gh
    Task { await model.refresh(roots, gh: gh, force: force) }
  }

  /// On GitHub (or not known yet) in the workspace's order, then the ones that are not (77F).
  private func ordered(_ projects: [(id: String, name: String, root: String)]) -> [(
    id: String, name: String, root: String
  )] {
    projects.filter { !model.offGitHub($0.root) } + projects.filter { model.offGitHub($0.root) }
  }

  private func section(_ project: (id: String, name: String, root: String)) -> some View {
    let off = model.offGitHub(project.root)
    let isFolded = model.folded[project.root] ?? off
    let load = model.byRoot[project.root]
    var repo: GitHubRepo?
    if case .ready(.ok(let r, _, _))? = load?.list { repo = r }
    return VStack(alignment: .leading, spacing: 10) {
      Button {
        model.folded[project.root] = !isFolded
      } label: {
        HStack(spacing: 6) {
          Image(systemName: isFolded ? "chevron.right" : "chevron.down")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 16)
          Text(verbatim: project.name).font(.system(size: 13, weight: .semibold))
          if let repo {
            Text(verbatim: "\(repo.owner)/\(repo.name)").foregroundStyle(.secondary)
          }
          if off { Text("不在 GitHub 上").foregroundStyle(.secondary) }
        }
        .font(.system(size: 13))
        .contentShape(.rect)
      }
      .buttonStyle(.stateQuiet)
      .accessibilityAddTraits(.isHeader)
      .accessibilityValue(isFolded ? Text("已折叠") : Text("已展开"))
      if !isFolded && !off {
        projectBody(project, load: load)
      }
    }
  }

  @ViewBuilder
  private func projectBody(_ project: (id: String, name: String, root: String), load: GitHubBoardModel.Load?)
    -> some View
  {
    switch load?.list {
    case .ready(.ok(let repo, let issues, let prs))?:
      let prsOnly = model.scope == .review
      if issues.isEmpty && prs.isEmpty {
        (prsOnly ? Text("没有请你审阅的 PR") : Text("没有打开的 issue 和 PR")).font(.system(size: 13)).foregroundStyle(.secondary)
          .padding(.leading, 22)
      } else {
        let shownIssues = issues.filter { GitHubFilter.matches($0, filter) }
        let shownPrs = prs.filter { GitHubFilter.matches($0.item, filter) }
        let linked = model.isPreview ? GitHubBoardPreview.linked : GitHubBoardModel.linkedSessions(store.file)
        let records = records
        HStack(alignment: .top, spacing: BoardTileStyle.columnGap) {
          if !prsOnly {
            column(
              "Issue", project: project, repo: repo, items: shownIssues.map { ($0, nil) }, linked: linked,
              records: records)
          }
          column(
            "PR", project: project, repo: repo, items: shownPrs.map { ($0.item, $0) }, linked: linked, records: [])
        }
      }
    case .ready(.error(let message))?:
      HStack(spacing: 8) {
        Text("查询失败：\(message)").foregroundStyle(Color(nsColor: .systemRed))
        Button("重试") { refresh(force: true) }.buttonStyle(.link)
      }
      .font(.system(size: 13))
      .padding(.leading, 22)
    default:
      Text("加载中…").font(.system(size: 13)).foregroundStyle(.secondary).padding(.leading, 22)
    }
  }

  private func column(
    _ label: String, project: (id: String, name: String, root: String), repo: GitHubRepo,
    items: [(BoardItem, BoardPr?)], linked: [String: PersistedSession], records: [IssueRecord]
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Text(verbatim: label).font(.system(size: 12, weight: .semibold))
        Text(verbatim: "\(items.count)").font(.system(size: 12)).foregroundStyle(.tertiary)
      }
      .padding(.leading, 22)
      .padding(.bottom, 4)
      .accessibilityAddTraits(.isHeader)
      ForEach(items, id: \.0.number) { item, pr in
        let key = "\(PullRequests.repoArg(repo).lowercased())#\(item.kind.rawValue)#\(item.number)"
        GitHubRow(
          item: item, pr: pr, linked: linked[key],
          claimed: pr == nil ? GitHubRows.record(records, repo: PullRequests.repoArg(repo), number: item.number) : nil,
          selected: model.open == .init(root: project.root, kind: item.kind, number: item.number),
          open: {
            let gh = services.gh
            Task {
              await model.openItem(.init(root: project.root, kind: item.kind, number: item.number), gh: gh)
            }
          }, enter: enterSession)
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: "\(project.name) · \(label)"))
  }

}

/// One issue or PR (77′B): icon · #号 · 标题 · labels and tags, then the fixed columns.
private struct GitHubRow: View {
  let item: BoardItem
  let pr: BoardPr?
  let linked: PersistedSession?
  /// 自动领取's record of this issue.
  let claimed: IssueRecord?
  let selected: Bool
  let open: () -> Void
  let enter: (String) -> Void
  @State private var hovered = false
  @Environment(StatusStore.self) private var status

  var body: some View {
    HStack(spacing: 6) {
      Button(action: open) {
        HStack(spacing: 6) {
          Image(systemName: pr == nil ? "smallcircle.filled.circle" : "arrow.triangle.pull")
            .foregroundStyle(pr?.draft == true ? .secondary : .primary)
            .frame(width: 16)
          Text(verbatim: "#\(item.number)").monospacedDigit().foregroundStyle(.secondary)
          Text(verbatim: item.title).lineLimit(1).truncationMode(.tail)
          ForEach(item.labels.prefix(3), id: \.self) { tag($0, attention: false) }
          if let pr {
            ForEach(Self.tags(pr), id: \.text) { tag($0.text, attention: $0.attention) }
          }
          Spacer(minLength: 8)
          if let pr { checks(pr).frame(width: 64, alignment: .trailing) }
          if linked == nil && claimed?.state != .queued {
            HStack(spacing: 3) {
              if item.comments > 0 {
                Image(systemName: "bubble.left")
                Text(verbatim: "\(item.comments)").monospacedDigit()
              }
            }
            .foregroundStyle(.secondary)
            .frame(width: 40, alignment: .trailing)
            .accessibilityLabel(item.comments > 0 ? Text("\(item.comments) 条评论") : Text(verbatim: ""))
            Text(
              verbatim: item.updatedAt > 0
                ? StatusRules.elapsed(Date().timeIntervalSince1970 - item.updatedAt / 1000) : ""
            )
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .frame(width: 56, alignment: .trailing)
          }
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)  // plain: the whole row draws its hover (StatePane)
      .help(Text(verbatim: item.title))
      if let linked {
        let awaiting = claimed?.state == .awaiting
        let glyph = GitHubRows.glyph(status.live(linked.id).glyph, awaiting: awaiting)
        Button {
          enter(linked.id)
        } label: {
          HStack(spacing: 4) {
            StatusGlyph(status: glyph)
            Text(verbatim: GitHubRows.linkedText(glyph, awaiting: awaiting, title: linked.title)).lineLimit(1)
          }
          .frame(maxWidth: 160, alignment: .trailing)
        }
        .buttonStyle(.stateQuiet)
        .help(Text("进入会话"))
      } else if claimed?.state == .queued {
        // Claimed, waiting for a free slot (Figma 146C): a hollow glyph and 排队 where the session goes.
        HStack(spacing: 4) {
          Image(systemName: "circle").font(.system(size: 11)).foregroundStyle(.secondary)
          Text("排队").foregroundStyle(.secondary)
        }
        .frame(maxWidth: 160, alignment: .trailing)
        .accessibilityElement(children: .combine)
      }
    }
    .font(.system(size: 13))
    .padding(.horizontal, 6)
    .frame(height: 28)
    .background {
      if selected {
        RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .selectedContentBackgroundColor).opacity(0.18))
      } else if hovered {
        StatePane(shape: .rounded(6))
      }
    }
    .onHover { hovered = $0 }
  }

  private func tag(_ text: String, attention: Bool) -> some View {
    Text(verbatim: text)
      .font(.system(size: 11))
      .foregroundStyle(attention ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(.secondary))
      .padding(.horizontal, 6)
      .frame(height: 18)
      .background(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
      .lineLimit(1)
      .fixedSize()
  }

  /// `prTags`: 草稿, then 待你审阅, 已批准 or 要求修改.
  static func tags(_ pr: BoardPr) -> [(text: String, attention: Bool)] {
    var out: [(String, Bool)] = []
    if pr.draft { out.append((String(ui: "草稿"), false)) }
    if pr.reviewRequestedFromMe {
      out.append((String(ui: "待你审阅"), true))
    } else if pr.review == .approved {
      out.append((String(ui: "已批准"), false))
    } else if pr.review == .changesRequested {
      out.append((String(ui: "要求修改"), true))
    }
    return out
  }

  /// `checksMark`: ✓ all passed, ✗ with how many failed, ○ still running; nothing without checks.
  @ViewBuilder
  private func checks(_ pr: BoardPr) -> some View {
    switch pr.checks.state {
    case .none: Color.clear.frame(height: 1)
    case .passing:
      Image(systemName: "checkmark").foregroundStyle(.green).help(Text("检查通过"))
        .accessibilityLabel(Text("检查通过"))
    case .pending:
      Image(systemName: "circle").foregroundStyle(.secondary).help(Text("检查进行中"))
        .accessibilityLabel(Text("检查进行中"))
    case .failing:
      HStack(spacing: 3) {
        Image(systemName: "xmark")
        Text("\(pr.checks.failing.count) 失败")
      }
      .foregroundStyle(Color(nsColor: .systemRed))
    }
  }
}

/// The item's detail (77′C / 77′D): the title bar, the meta line, a PR's branches, size, review and checks, the body
/// and the latest comments. GitHub text is shown as plain Markdown; links open in the browser.
struct GitHubDetailSheet: View {
  let model: GitHubBoardModel
  let item: GitHubBoardModel.OpenItem
  /// 交给 agent: the 新建会话 sheet with the item's task.
  let handOff: (HandTask) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: item.kind == .pr ? "arrow.triangle.pull" : "smallcircle.filled.circle")
        Text(verbatim: "#\(item.number)").monospacedDigit().foregroundStyle(.secondary)
        if case .ok(let detail)? = model.detail {
          Text(verbatim: detail.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
          Text(verbatim: "\(detail.repo.owner)/\(detail.repo.name)").foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 12)
        if case .ok(let detail)? = model.detail, let url = URL(string: detail.url), url.scheme == "https" {
          Button("在 GitHub 打开") { openURL(url) }
        }
        if let message = model.handing.message {
          Text(verbatim: message).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(message)
        }
        if case .ok(let detail)? = model.detail {
          Button(model.handing.busy ? "正在拉取 PR…" : "交给 agent") {
            Task { if let task = await model.handTask(detail, item: item) { handOff(task) } }
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(model.handing.busy)
        }
        Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .font(.system(size: 13))
      .padding(.horizontal, 16)
      .frame(height: 48)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          switch model.detail {
          case .ok(let detail)?: content(detail)
          case .failed(let message)?:
            Text("查询失败：\(message)").foregroundStyle(Color(nsColor: .systemRed))
          case nil: Text("加载中…").foregroundStyle(.secondary)
          }
        }
        .font(.system(size: 13))
        .textSelection(.enabled)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(width: 880)
    .frame(minHeight: 240, maxHeight: 720)
  }

  @ViewBuilder
  private func content(_ d: BoardDetail) -> some View {
    let now = Date().timeIntervalSince1970
    let ago = { (ms: Double) in ms > 0 ? StatusRules.elapsed(now - ms / 1000) : "" }
    var meta: [String] = [stateWord(d)]
    let _ = meta.append(String(ui: "\(d.author) \(ago(d.createdAt)) 前创建"))
    let _ = d.labels.isEmpty ? () : meta.append(d.labels.joined(separator: "、"))
    let _ = d.assignees.isEmpty ? () : meta.append(String(ui: "指派给 \(d.assignees.joined(separator: "、"))"))
    Text(verbatim: meta.joined(separator: " · ")).foregroundStyle(.secondary)
    if let pr = d.pr {
      Text(
        verbatim:
          "\(pr.headRef) → \(pr.baseRef) · +\(pr.additions) −\(pr.deletions) · \(String(ui: "\(pr.changedFiles) 个文件"))"
      )
      .foregroundStyle(.secondary)
      if !pr.checks.isEmpty {
        Text("检查").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        ForEach(pr.checks, id: \.name) { check in
          HStack(spacing: 6) {
            switch check.verdict {
            case .passed: Image(systemName: "checkmark").foregroundStyle(.green)
            case .failed: Image(systemName: "xmark").foregroundStyle(Color(nsColor: .systemRed))
            case .pending: Image(systemName: "circle").foregroundStyle(.secondary)
            }
            Text(verbatim: check.name)
            Spacer()
            if check.verdict == .failed, let at = check.completedAt {
              Text("失败 · \(ago(at)) 前").foregroundStyle(.secondary)
            } else if check.verdict == .pending {
              Text("进行中").foregroundStyle(.secondary)
            }
          }
          .accessibilityElement(children: .combine)
        }
      }
    }
    Divider()
    Text(markdown(d.body.isEmpty ? String(ui: "*没有正文*") : d.body))
    if !d.comments.isEmpty {
      Divider()
      Text("评论").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
      if d.commentCount > d.comments.count, let url = URL(string: d.url), url.scheme == "https" {
        Button("更早的 \(d.commentCount - d.comments.count) 条在 GitHub 上") { openURL(url) }.buttonStyle(.link)
      }
      ForEach(Array(d.comments.enumerated()), id: \.offset) { _, comment in
        VStack(alignment: .leading, spacing: 4) {
          Text(verbatim: "\(comment.author) · \(ago(comment.createdAt))").font(.system(size: 12))
            .foregroundStyle(.secondary)
          Text(markdown(comment.body))
        }
      }
    }
  }

  private func stateWord(_ d: BoardDetail) -> String {
    if d.pr?.draft == true && d.state == .open { return String(ui: "草稿") }
    switch d.state {
    case .open: return String(ui: "打开")
    case .merged: return String(ui: "已合并")
    case .closed: return String(ui: "已关闭")
    }
  }

  /// GitHub Markdown as inline-styled text; nothing is loaded (no images), links open in the browser.
  private func markdown(_ text: String) -> AttributedString {
    (try? AttributedString(
      markdown: text,
      options: .init(
        interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)))
      ?? AttributedString(text)
  }
}
