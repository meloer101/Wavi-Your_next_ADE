// The right panel's Worktree view (Figma 138K, PRD F17; the Electron app's src/renderer/panels/worktree/WorktreeView.tsx):
// every git worktree of the shown session's project, one row each — the most urgent session's status, the branch and
// its folder, then the commits of its own and the session count (已合并 once merged), and the conflict radar's 冲突 /
// 落后. Worktrees without a session sit in 可清理 (one 全部清理 for all) / 没有会话 as in the Electron view. A click
// switches to the worktree's session and opens the row into what it has no room for: the radar's lines, its
// uncommitted files, its PR, and the actions 合并到 <base>…, 打开文件夹, 更多 (在此新建会话, 复制路径, 删除 worktree…) and
// 推送 / 创建 PR / 打开 PR / 合并 PR. ⇧ / ⌘ click picks rows; a picked row's menu or ⌫ deletes them, Esc drops the pick.
import AppKit
import SwiftUI
import WaviKit

struct WorktreeView: View {
  let context: InspectorContext

  var body: some View {
    if context.preview {
      WorktreeList(
        groups: WorktreePreviewData.groups, selected: WorktreePreviewData.selectedKey,
        changes: WorktreePreviewData.changes, picked: [], env: WorktreeRowEnv()
      )
      .environment(HoverCards())
    } else if let root = context.projectRoot {
      LiveWorktrees(context: context, root: root).id(root)
    } else {
      Spacer(minLength: 0)
    }
  }
}

/// The pane header's + (WorktreeView.tsx: 新建会话 · ⌘N on the project).
struct WorktreePaneActions: View {
  let context: InspectorContext
  @Environment(\.inspectorActions) private var actions
  @Environment(WorkspaceStore.self) private var store

  var body: some View {
    PaneAction(title: "新建会话", symbol: "plus") {
      actions.newSession(store.project(of: context.sessionId)?.id, nil)
    }
  }
}

/// What a row can do and show beyond its own data; the preview's does nothing.
@MainActor
struct WorktreeRowEnv {
  var radar: (WorktreeRow) -> RadarMark? = { _ in nil }
  var git: (WorktreeRow) -> GitButtonState? = { _ in nil }
  var pr: (WorktreeRow) -> PullRequestInfo? = { _ in nil }
  var agents: [CliAgent] = []
  var busy = false
  var stepRunning = false
  /// A plain click (the row is expanded: collapse it), a ⇧ click (`range`) or a ⌘ click.
  var click: (WorktreeRow, _ expanded: Bool) -> Void = { _, _ in }
  var pick: (WorktreeRow, _ range: Bool) -> Void = { _, _ in }
  var merge: (WorktreeRow) -> Void = { _ in }
  var reveal: (WorktreeRow) -> Void = { _ in }
  /// 让 agent rebase: the agent it goes to (nil: no agent session in the worktree), and the hand-off.
  var rebaseAgent: (WorktreeRow) -> String? = { _ in nil }
  var rebase: (WorktreeRow, RadarMark) -> Void = { _, _ in }
  var step: (WorktreeRow, GitStepId) -> Void = { _, _ in }
  var start: (WorktreeRow, AgentKind) -> Void = { _, _ in }
  var copy: (WorktreeRow) -> Void = { _ in }
  var delete: (WorktreeRow) -> Void = { _ in }
  /// What the picked rows' 删除 would remove.
  /// The row's hover card (Figma 146B); nil while rows are picked.
  var card: ((WorktreeRow) -> AnyView)?
  var pickedCount = 0
  var deletePicked: () -> Void = {}
  var cleanAll: ([WorktreeRow]) -> Void = { _ in }
}

/// The view on a workspace: git's listing joined with the store's worktrees and the sessions' live status.
private struct LiveWorktrees: View {
  let context: InspectorContext
  @State private var model: WorktreePanelModel
  @Environment(WorkspaceStore.self) private var store
  @Environment(StatusStore.self) private var status
  @Environment(WorktreeWatches.self) private var watches
  @Environment(WorktreeServices.self) private var services
  @Environment(SessionTabs.self) private var tabs
  @Environment(Terminals.self) private var terminals
  @Environment(GitButtons.self) private var gitButtons
  @Environment(\.inspectorActions) private var actions
  @FocusState private var focused: Bool
  @State private var cards = HoverCards()
  @State private var side = MenuAnchor.Box()

  init(context: InspectorContext, root: String) {
    self.context = context
    _model = State(initialValue: WorktreePanelModel(root: root))
  }

  private var project: Project? { store.project(of: context.sessionId) }

  /// The project's workspace worktrees (not archived).
  private var records: [PersistedWorktree] { WorktreeRowInputs.records(store, projectId: project?.id) }

  /// Per worktree id, its sessions with their live status.
  private var sessions: [String: [WorktreeSession]] { WorktreeRowInputs.sessions(store, status, records: records) }

  var body: some View {
    let records = records
    let sessions = sessions
    let groups =
      model.listing.map {
        WorktreeRows.build(
          $0, records: records.map { WorktreeRecord(id: $0.id, path: $0.path) }, sessions: sessions,
          root: context.projectRoot)
      } ?? WorktreeGroups()
    let shownWorktree = store.worktree(of: context.sessionId)?.id
    // While rows are picked none is expanded: the details and their buttons are for one row only.
    let drawnKeys = Set(groups.all.map(\.key))
    let picked = model.selection.filter { drawnKeys.contains($0) }
    let selected =
      picked.isEmpty ? WorktreeRows.selected(groups.all, picked: model.picked, worktreeId: shownWorktree) : nil
    VStack(alignment: .leading, spacing: 6) {
      if let notice = model.notice {
        Text(verbatim: notice)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 8)
          .accessibilityAddTraits(.updatesFrequently)
      }
      if let empty = emptyText {
        Text(empty)
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        WorktreeList(
          groups: groups, selected: selected?.key, changes: model.changes, picked: Set(picked),
          env: env(picked: picked, groups: groups)
        )
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.delete, .deleteForward, .escape]) { press in
          guard !picked.isEmpty, !press.modifiers.contains(.command), !press.modifiers.contains(.option),
            !press.modifiers.contains(.control)
          else { return .ignored }
          if press.key == .escape {
            model.selection = []
          } else {
            Task { await model.deletePicked() }
          }
          return .handled
        }
      }
    }
    .background(MenuAnchor(box: side))
    .environment(cards)
    .environment(\.cardSide, side)
    .onDisappear { cards.close() }
    .onChange(of: picked.isEmpty) { _, empty in if !empty { cards.close() } }
    .task {
      model.host = WorktreeHost(
        store: store, tabs: tabs, terminals: terminals, status: status, services: services,
        select: { [actions] id in actions.select(id) }, shown: { [model] in model.shownSession ?? "" })
      #if DEBUG
        WorktreePanelCheck.startIfRequested(model)
        WorktreeActionsCheck.startIfRequested(model)
        WorktreeCheck.panel = model
      #endif
      await model.run(watches)
    }
    .onChange(of: records.map(\.path), initial: true) { _, paths in model.knownPaths = paths }
    .onChange(of: groups, initial: true) { _, groups in model.drawn = groups }
    .onChange(of: context.sessionId, initial: true) { _, id in model.shownSession = id }
    .onChange(of: shownWorktree) {
      // Switching sessions moves the selection to the new session's worktree and drops the pick.
      model.picked = nil
      model.selection = []
    }
    .onChange(of: picked.isEmpty) { _, empty in if !empty { focused = true } }
    .onChange(of: Self.sessionKeys(sessions), initial: true) { _, keys in model.sessionsChanged(keys) }
    .onChange(of: selected.map { [$0.info.path, $0.info.base ?? ""] }, initial: true) {
      model.followChanges(of: selected?.info.path, base: selected?.info.base)
    }
    .onChange(of: selected.flatMap { $0.recordPath.flatMap(services.prStatus) }) {
      // A new PR status (created, merged) can change what the preflight says.
      if let path = selected?.info.path, let read = model.gitChanges, read.path == path {
        model.loadPreflight(path, changes: read.changes)
      }
    }
    .sheet(item: $model.merge) { sheet in
      MergeSheetView(model: sheet) { model.closeMerge() }
    }
    .alert(
      Text(verbatim: model.confirmation?.message ?? ""),
      isPresented: Binding(
        get: { model.confirmation != nil }, set: { if !$0 { model.answerPending(false) } }),
      presenting: model.confirmation
    ) { confirmation in
      Button(role: .destructive) {
        model.answerPending(true)
      } label: {
        Text(verbatim: confirmation.confirmLabel)
      }
      Button("取消", role: .cancel) { model.answerPending(false) }
    } message: { confirmation in
      Text(verbatim: confirmation.detail)
    }
  }

  private func env(picked: [String], groups: WorktreeGroups) -> WorktreeRowEnv {
    let model = model
    let services = services
    let root = model.root
    let pickedRows = groups.all.filter { picked.contains($0.key) }
    return WorktreeRowEnv(
      radar: { row in row.recordPath.flatMap { services.radarMark(root: root, worktree: $0) } },
      git: { row in model.gitState(row, agentTitle: model.agentTitle(row)) },
      pr: { row in row.recordPath.flatMap { services.prStatus($0)?.pr } },
      agents: store.agents.listed, busy: model.busy, stepRunning: model.stepRunning,
      click: { [context] row, expanded in
        let target = context.worktrees.first { $0.path == row.openPath || $0.path == row.info.path }?.sessions.first
        model.select(row, expanded: expanded, target: target)
      },
      pick: { row, range in model.pick(row, range: range) },
      merge: { model.openMerge($0) },
      reveal: { NSWorkspace.shared.open(URL(fileURLWithPath: $0.openPath)) },
      rebaseAgent: { row in model.rebaseTarget(row).map { $0.kind.agent?.spec.label ?? "agent" } },
      rebase: { [gitButtons, actions] row, mark in
        Task { await model.rebaseWithAgent(row, mark: mark, gitButtons: gitButtons, select: actions.select) }
      },
      step: { row, id in Task { await model.runGitStep(id, row: row, agentTitle: model.agentTitle(row)) } },
      start: { row, kind in model.startSession(row, kind: kind) },
      copy: { model.copyPath($0) },
      delete: { row in Task { await model.delete(row) } },
      card: picked.isEmpty
        ? { [status, services, actions] row in
          AnyView(WorktreeCard.live(row, root: root, status: status, services: services, open: actions.select))
        } : nil,
      pickedCount: WorktreeDeleteRules.cleanupPlan(pickedRows).remove.count,
      deletePicked: { Task { await model.deletePicked() } },
      cleanAll: { rows in Task { await model.cleanUp(rows) } })
  }

  private var emptyText: LocalizedStringKey? {
    if !model.loaded { return "正在读取 worktree…" }
    if model.listing == nil { return model.failed ? "无法读取 worktree" : "不是 git 仓库" }
    return nil
  }

  /// Per worktree id: its sessions and their states, to tell which worktrees a session change touched.
  private static func sessionKeys(_ sessions: [String: [WorktreeSession]]) -> [String: String] {
    sessions.mapValues { $0.map { "\($0.id):\($0.status);" }.joined() }
  }
}

/// The rows (138K): the working list, then 可清理 (with 全部清理) and 没有会话 under their headers.
private struct WorktreeList: View {
  let groups: WorktreeGroups
  let selected: String?
  let changes: WorktreePanelModel.Changes?
  let picked: Set<String>
  let env: WorktreeRowEnv

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 4) {
        rows(groups.working)
        if !groups.cleanable.isEmpty {
          header("可清理", count: groups.cleanable.count) {
            Button("全部清理") { env.cleanAll(groups.cleanable) }
              .buttonStyle(.stateQuiet)
              .font(.caption)
              .disabled(env.busy)
          }
          rows(groups.cleanable)
        }
        if !groups.idle.isEmpty {
          header("没有会话", count: groups.idle.count) { EmptyView() }
          rows(groups.idle)
        }
      }
    }
    .scrollIndicators(.automatic)
  }

  private func rows(_ rows: [WorktreeRow]) -> some View {
    ForEach(rows) { row in
      WorktreeRowView(
        row: row, selected: row.key == selected, picked: picked.contains(row.key),
        changes: row.key == selected ? changes : nil, env: env)
    }
  }

  private func header(_ title: LocalizedStringKey, count: Int, @ViewBuilder trailing: () -> some View) -> some View {
    HStack(spacing: 6) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      Text(verbatim: "\(count)").font(.caption).foregroundStyle(.tertiary)
      Spacer(minLength: 0)
      trailing()
    }
    .padding(.horizontal, 8)
    .padding(.top, 8)
    .accessibilityAddTraits(.isHeader)
  }
}

/// One worktree (138K): status glyph, branch over folder, the counts and the radar on the right; selected, it carries
/// the fill and opens into its details and actions; picked, it carries the selection tint.
private struct WorktreeRowView: View {
  let row: WorktreeRow
  let selected: Bool
  let picked: Bool
  let changes: WorktreePanelModel.Changes?
  let env: WorktreeRowEnv
  @Environment(HoverCards.self) private var cards
  @Environment(\.cardSide) private var side
  @State private var anchor = MenuAnchor.Box()

  var body: some View {
    let radar = env.radar(row)
    VStack(alignment: .leading, spacing: 8) {
      Button {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) || flags.contains(.command) {
          env.pick(row, flags.contains(.shift))
        } else {
          env.click(row, selected)
        }
      } label: {
        HStack(spacing: 8) {
          StatusGlyph(status: row.status ?? .exited)
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: row.name)
              .font(.subheadline)
              .lineLimit(1)
            Text(verbatim: row.place)
              .font(.caption)
              .foregroundStyle(.tertiary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          Spacer(minLength: 8)
          if !row.meta.isEmpty {
            Text(verbatim: row.meta)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .help(behindHelp)
          }
          if let radar { RadarTagView(mark: radar) }
        }
        .contentShape(.rect)
      }
      .buttonStyle(.stateLine)
      .background(MenuAnchor(box: anchor))
      .onHover { inside in
        guard inside, let card = env.card else { return cards.leave() }
        cards.enter("worktree:\(row.key)", anchor: anchor.view, side: side?.view) { card(row) }
      }
      .onDisappear { cards.close("worktree:\(row.key)") }
      .accessibilityAddTraits(selected || picked ? .isSelected : [])
      .contextMenu {
        // A row that is not picked has no menu here; a picked one offers only 删除 (PRD v1.216 ③).
        if picked {
          if env.pickedCount > 0 {
            Button(String(ui: "删除 \(env.pickedCount) 个 worktree…"), action: env.deletePicked)
              .disabled(env.busy)
          } else {
            Button("没有可以删除的") {}.disabled(true)
          }
        }
      }
      if selected { details(radar) }
    }
    .padding(8)
    .background(background, in: .rect(cornerRadius: 10))
  }

  private var background: AnyShapeStyle {
    if picked { return AnyShapeStyle(.tint.quaternary) }
    return selected ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear)
  }

  /// 落后 <base> N 个提交, as the Electron row's tooltip says it.
  private var behindHelp: Text {
    guard let base = row.info.base, let behind = row.info.behind, behind > 0 else { return Text(verbatim: "") }
    return Text("落后 \(base) \(behind) 个提交")
  }

  @ViewBuilder
  private func details(_ radar: RadarMark?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if let radar {
        VStack(alignment: .leading, spacing: 3) {
          ForEach(Array(RadarDetailLine.lines(radar).enumerated()), id: \.offset) { RadarLineView(line: $0.element) }
        }
        .accessibilityElement(children: .contain)
      }
      if let changes, changes.failed {
        Text("无法读取未提交的改动").font(.caption).foregroundStyle(.secondary)
      } else if let changes, !changes.files.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          Text("未提交 \(changes.files.count + changes.omitted) 个文件")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          ForEach(changes.files, id: \.path) { FileLine(change: $0) }
          if changes.omitted > 0 {
            Text("还有 \(changes.omitted) 个").font(.caption).foregroundStyle(.tertiary)
          }
        }
        .accessibilityElement(children: .contain)
      }
      let git = row.info.base != nil ? env.git(row) : nil
      if let pr = env.pr(row) { PrLine(pr: pr, branch: row.info.branch, base: git?.base ?? row.info.base) }
      HStack(spacing: 8) {
        // No base on the base itself; once merged, nothing to merge.
        if let base = row.info.base, !row.info.merged {
          Button {
            env.merge(row)
          } label: {
            Text("合并到 \(base)…")
          }
          .disabled(row.info.prunable != nil)
        }
        Button("打开文件夹") { env.reveal(row) }
          .disabled(row.info.prunable != nil)
        // The base moved on (or a rebase would conflict): the instruction goes to the worktree's agent (Figma 142I).
        if let radar, ConflictRadarRules.wantsRebase(radar.selfWorktree), let agent = env.rebaseAgent(row) {
          Button("让 agent rebase") { env.rebase(row, radar) }
            .help(Text("把 rebase 说明放进 \(agent) 的输入行，看过后按回车发送"))
        }
        Spacer(minLength: 0)
        moreMenu
      }
      if let git { GitStepsRow(row: row, state: git, env: env) }
    }
    .controlSize(.small)
    .padding(.leading, 24)
  }

  /// 更多: 在此新建会话 › agents · 复制路径 · 删除 worktree… (actions.ts `openRowMenu`).
  private var moreMenu: some View {
    Menu {
      Menu("在此新建会话") {
        ForEach(env.agents, id: \.self) { agent in
          Button(agent.spec.label) { env.start(row, .agent(agent)) }
        }
        Divider()
        Button("终端") { env.start(row, .shell) }
      }
      .disabled(row.info.prunable != nil)
      Button("复制路径") { env.copy(row) }
      Divider()
      Button("删除 worktree…") { env.delete(row) }
        .disabled(row.info.isMain || env.busy)
    } label: {
      Image(systemName: "ellipsis")
    }
    .menuIndicator(.hidden)
    .fixedSize()
    .help(Text("更多"))
    .accessibilityLabel(Text("更多"))
  }
}

/// The worktree's PR (PRD F16, the Electron hover card's PR line): number, state and checks, and the branch it goes
/// into.
private struct PrLine: View {
  let pr: PullRequestInfo
  let branch: String?
  let base: String?

  var body: some View {
    let description = PullRequests.prDescription(pr, lang: WorktreeGit.lang)
    HStack(spacing: 6) {
      Image(systemName: "arrow.triangle.pull").font(.caption)
      Text(verbatim: description).font(.caption).lineLimit(1)
      if let branch, let base {
        Text(verbatim: "\(branch) → \(base)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .help(Text(verbatim: description))
  }
}

/// 推送 / 创建 PR (or 打开 PR #N) / 合并 PR: the git button's steps for this worktree, each greyed with its reason.
private struct GitStepsRow: View {
  let row: WorktreeRow
  let state: GitButtonState
  let env: WorktreeRowEnv

  var body: some View {
    HStack(spacing: 8) {
      ForEach(WorktreePanelModel.gitSteps, id: \.self) { id in
        if let step = GitButton.stepOf(state, id) {
          Button {
            env.step(row, id)
          } label: {
            Text(verbatim: step.count.map { "\(step.label) \($0.way == .up ? "↑" : "↓")\($0.n)" } ?? step.label)
          }
          .disabled(step.blocker != nil || env.stepRunning)
          .help(Text(verbatim: help(step)))
        }
      }
    }
  }

  /// Why it cannot run; for 创建 PR, where the PR goes.
  private func help(_ step: GitStep) -> String {
    if let blocker = step.blocker { return blocker }
    if step.id == .pr, let branch = row.info.branch { return "\(branch) → \(state.base)" }
    return step.label
  }
}

/// One uncommitted file: git's letter, the path, its line counts.
private struct FileLine: View {
  let change: GitFileChange

  var body: some View {
    HStack(spacing: 6) {
      Text(verbatim: change.untracked == true ? "?" : change.status.rawValue)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .frame(width: 10)
      Text(verbatim: change.path)
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.head)
      Spacer(minLength: 6)
      if let added = change.added, let removed = change.removed {
        Text(verbatim: "+\(added) −\(removed)")
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
      }
    }
  }
}

/// What a project's worktree rows are built from beside git's listing: its workspace worktrees (not archived) and,
/// per worktree id, its sessions with their live status. The Worktree view and the Git graph's worktree cards read
/// the same.
@MainActor
enum WorktreeRowInputs {
  static func records(_ store: WorkspaceStore, projectId: String?) -> [PersistedWorktree] {
    guard let projectId else { return [] }
    return store.file.worktrees.filter { $0.projectId == projectId && $0.archived == nil }
  }

  static func sessions(
    _ store: WorkspaceStore, _ status: StatusStore, records: [PersistedWorktree]
  ) -> [String: [WorktreeSession]] {
    let ids = Set(records.map(\.id))
    var map: [String: [WorktreeSession]] = [:]
    for session in store.file.sessions where ids.contains(session.worktreeId) {
      map[session.worktreeId, default: []].append(
        WorktreeSession(
          id: session.id, title: session.title, kind: session.kind, status: status.live(session.id).glyph,
          lastActivityAt: session.lastActivityAt))
    }
    return map
  }
}
