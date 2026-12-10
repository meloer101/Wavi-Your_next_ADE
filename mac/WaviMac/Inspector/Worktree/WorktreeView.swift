// The right panel's Worktree view (Figma 138K, PRD F17; the Electron app's src/renderer/panels/worktree/WorktreeView.tsx):
// every git worktree of the shown session's project, one row each — the most urgent session's status, the branch and
// its folder, then the commits of its own and the session count (已合并 once merged). Worktrees without a session sit
// in 可清理 / 没有会话 as in the Electron view. The selected row (the user's pick, else the shown session's worktree)
// opens into what the row has no room for: its uncommitted files and the actions 合并到 <base>… and 打开文件夹.
import AppKit
import SwiftUI
import WaviKit

struct WorktreeView: View {
  let context: InspectorContext

  var body: some View {
    if context.preview {
      WorktreeList(
        groups: WorktreePreviewData.groups, selected: WorktreePreviewData.selectedKey,
        changes: WorktreePreviewData.changes, select: { _, _ in }, merge: { _ in }, reveal: { _ in })
    } else if let root = context.projectRoot {
      LiveWorktrees(context: context, root: root).id(root)
    } else {
      Spacer(minLength: 0)
    }
  }
}

/// The view on a workspace: git's listing joined with the store's worktrees and the sessions' live status.
private struct LiveWorktrees: View {
  let context: InspectorContext
  @State private var model: WorktreePanelModel
  @Environment(WorkspaceStore.self) private var store
  @Environment(StatusStore.self) private var status
  @Environment(WorktreeWatches.self) private var watches

  init(context: InspectorContext, root: String) {
    self.context = context
    _model = State(initialValue: WorktreePanelModel(root: root))
  }

  private var project: Project? { store.project(of: context.sessionId) }

  /// The project's workspace worktrees (not archived).
  private var records: [PersistedWorktree] {
    _ = store.shell
    guard let project else { return [] }
    return store.file.worktrees.filter { $0.projectId == project.id && $0.archived == nil }
  }

  /// Per worktree id, its sessions with their live status.
  private var sessions: [String: [WorktreeSession]] {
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
    let selected = WorktreeRows.selected(groups.all, picked: model.picked, worktreeId: shownWorktree)
    Group {
      if let empty = emptyText {
        Text(empty)
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        WorktreeList(
          groups: groups, selected: selected?.key, changes: model.changes,
          select: { row, expanded in model.select(row, expanded: expanded) },
          merge: { model.openMerge($0) },
          reveal: { NSWorkspace.shared.open(URL(fileURLWithPath: $0.openPath)) })
      }
    }
    .task {
      #if DEBUG
        WorktreePanelCheck.startIfRequested(model)
      #endif
      await model.run(watches)
    }
    .onChange(of: records.map(\.path), initial: true) { _, paths in
      model.knownPaths = paths
      WorktreeGit.setProjectRoots(store.file.projects.map(\.rootPath))
    }
    .onChange(of: groups, initial: true) { _, groups in model.drawn = groups }
    .onChange(of: context.sessionId, initial: true) { _, id in model.shownSession = id }
    .onChange(of: shownWorktree) { model.picked = nil }
    .onChange(of: Self.sessionKeys(sessions), initial: true) { _, keys in model.sessionsChanged(keys) }
    .onChange(of: selected.map { [$0.info.path, $0.info.base ?? ""] }, initial: true) {
      model.followChanges(of: selected?.info.path, base: selected?.info.base)
    }
    .sheet(item: $model.merge) { sheet in
      MergeSheetView(model: sheet) { model.closeMerge() }
    }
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

/// The rows (138K): the working list, then 可清理 and 没有会话 under their headers.
private struct WorktreeList: View {
  let groups: WorktreeGroups
  let selected: String?
  let changes: WorktreePanelModel.Changes?
  let select: (WorktreeRow, Bool) -> Void
  let merge: (WorktreeRow) -> Void
  let reveal: (WorktreeRow) -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 4) {
        rows(groups.working)
        if !groups.cleanable.isEmpty {
          header("可清理", count: groups.cleanable.count)
          rows(groups.cleanable)
        }
        if !groups.idle.isEmpty {
          header("没有会话", count: groups.idle.count)
          rows(groups.idle)
        }
      }
    }
    .scrollIndicators(.automatic)
  }

  private func rows(_ rows: [WorktreeRow]) -> some View {
    ForEach(rows) { row in
      WorktreeRowView(
        row: row, selected: row.key == selected, changes: row.key == selected ? changes : nil,
        select: { select(row, row.key == selected) }, merge: { merge(row) }, reveal: { reveal(row) })
    }
  }

  private func header(_ title: LocalizedStringKey, count: Int) -> some View {
    HStack(spacing: 6) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      Text(verbatim: "\(count)").font(.caption).foregroundStyle(.tertiary)
    }
    .padding(.horizontal, 8)
    .padding(.top, 8)
    .accessibilityAddTraits(.isHeader)
  }
}

/// One worktree (138K): status glyph, branch over folder, the counts on the right; selected, it carries the fill and
/// opens into its uncommitted files and actions.
private struct WorktreeRowView: View {
  let row: WorktreeRow
  let selected: Bool
  let changes: WorktreePanelModel.Changes?
  let select: () -> Void
  let merge: () -> Void
  let reveal: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button(action: select) {
        HStack(spacing: 8) {
          StatusGlyph(status: row.status ?? .exited)
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: row.name)
              .font(.subheadline.weight(.semibold))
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
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(selected ? .isSelected : [])
      if selected { details }
    }
    .padding(8)
    .background(selected ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
  }

  /// 落后 <base> N 个提交, as the Electron row's tooltip says it.
  private var behindHelp: Text {
    guard let base = row.info.base, let behind = row.info.behind, behind > 0 else { return Text(verbatim: "") }
    return Text("落后 \(base) \(behind) 个提交")
  }

  @ViewBuilder
  private var details: some View {
    VStack(alignment: .leading, spacing: 8) {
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
      HStack(spacing: 8) {
        // No base on the base itself; once merged, nothing to merge.
        if let base = row.info.base, !row.info.merged {
          Button(action: merge) { Text("合并到 \(base)…") }
            .disabled(row.info.prunable != nil)
        }
        Button("打开文件夹", action: reveal)
          .disabled(row.info.prunable != nil)
      }
      .controlSize(.small)
    }
    .padding(.leading, 24)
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
