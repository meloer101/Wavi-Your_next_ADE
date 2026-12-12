// 组长 · leader 会话 (PRD F21 v1.198, Figma 148A–C): one terminal Claude Code or Codex per project that hands work out
// and decides with the user. Made from the project menu's 新建 leader… or the new-session sheet's 作为 leader (设置 ·
// 自动化 · leader 会话 must be on); it runs in the main checkout and launches with its own flags (DispatchHub
// `launchExtra`). Its header says how often reports woke it this hour; `wavi tell` puts a question on its row until the
// user answers in its terminal; `wavi adopt` takes a user's session under it through the confirm bar.
import SwiftUI
import WaviCore
import WaviKit

extension DispatchHub {
  /// 设置 · 自动化 · leader 会话.
  static var leaderOn: Bool { SettingsFile.shared.settings.dispatch.leader }

  /// What the new-session sheet offers for 作为 leader; nil while the setting is off.
  func leaderOffer(_ store: WorkspaceStore, on: Bool = false) -> LeaderOffer? {
    guard Self.leaderOn else { return nil }
    let leaderless = Set(store.file.projects.map(\.id).filter { store.leader(of: $0) == nil })
    return LeaderOffer(leaderless: leaderless, on: on, check: service?.leaderCheck())
  }

  /// The sheet's 创建 leader (NewSessionSheet.tsx `addLeaderSession`): the session in the main checkout, its task as
  /// the first message, then the project's leader before its terminal launches (so it launches with a leader's flags).
  static func createLeader(
    _ request: NewSessionRequest, store: WorkspaceStore, terminals: Terminals, guis: GuiSessions
  ) -> String? {
    guard Self.leaderOn, store.leader(of: request.project) == nil, Dispatch.canLead(request.agent),
      let agent = request.agent.agent
    else { return nil }
    let text = request.task?.trimmingCharacters(in: .whitespacesAndNewlines)
    var launch = AgentLaunchOptions()
    let onCommandLine = text.map { !$0.isEmpty && AgentLaunch.promptOnCommandLine(agent) } ?? false
    if onCommandLine { launch.initialPrompt = text }
    guard let id = store.create(request, launch: launch) else { return nil }
    guard store.setLeader(project: request.project, session: id) else { return id }
    if !onCommandLine, let text, !text.isEmpty {
      let driver = SessionDriver(store: store, terminals: terminals, guis: guis)
      Task { _ = await driver.send(id, text) }
    }
    return id
  }

  /// How many times reports woke this leader in the last hour (SessionHeader.tsx `LeaderMeta`).
  func wokenThisHour(_ id: String) -> Int {
    Dispatch.wakesThisHour(reportQueue(id), now: now())
  }
}

extension DispatchHub {
  /// Closed sessions leave the workspace; a dispatched snapshot's worktree (a read-only copy of its dispatcher's tree,
  /// `--base snapshot`) goes with its last session (session-actions.ts `closeSessionNow`): removed without force, so a
  /// worktree git will not remove stays, its record with it.
  static func close(_ ids: [String], store: WorkspaceStore) {
    let closing = Set(ids)
    var snapshots: [(id: String, root: String, path: String)] = []
    for id in ids {
      guard let session = store.session(id), session.dispatchSnapshot, let worktree = store.worktree(of: id),
        !worktree.isMain, !snapshots.contains(where: { $0.id == worktree.id }),
        let root = store.file.projects.first(where: { $0.id == worktree.projectId })?.rootPath,
        !store.file.sessions.contains(where: { $0.worktreeId == worktree.id && !closing.contains($0.id) })
      else { continue }
      snapshots.append((worktree.id, root, worktree.path))
    }
    store.remove(ids)
    for snapshot in snapshots {
      Task {
        let result = await Task.detached { () -> WorktreeRemoveResult? in
          try? await GitWorktreeService(runner: WorktreeGit.runner).removeWorktree(
            snapshot.root, path: snapshot.path, force: false)
        }.value
        if case .removed? = result { store.forgetWorktrees([snapshot.id]) }
      }
    }
  }
}

/// `leader · 本小时叫醒 N 次` in a leader's header (Figma 148C).
struct LeaderBadge: View {
  let session: String
  @Environment(DispatchHub.self) private var hub

  var body: some View {
    if hub.isLeader(session) {
      let _ = hub.queueVersion
      TimelineView(.periodic(from: .now, by: 60)) { _ in
        HStack(spacing: 6) {
          Text(verbatim: "leader").fontWeight(.medium)
          Text("本小时叫醒 \(hub.wokenThisHour(session)) 次").foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("leader-meta")
      }
    }
  }
}

/// `由「…」派出` in a dispatched child's header (Figma 148E): who started it, when, and that its report goes back there;
/// a click shows the dispatcher.
struct DispatchedByChip: View {
  let session: String
  let open: (String) -> Void
  @Environment(DispatchHub.self) private var hub
  @Environment(WorkspaceStore.self) private var store

  var body: some View {
    if let child = store.session(session), let parentId = child.dispatchedBy, let parent = store.session(parentId) {
      let role = hub.isLeader(parentId) ? "leader" : String(ui: "派活方")
      let started = ScheduleLabels.clock(child.startedAt, zone: .current)
      let how = child.kind.agent.map { "wavi run \($0.rawValue)" } ?? "wavi run"
      Button {
        open(parentId)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "person.fill").font(.system(size: 11))
          Text("由「\(parent.title)」派出").lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .frame(maxWidth: 260)
      .help(String(ui: "\(role) 在 \(started) 派出\n\(how) · 报告会送回 \(role)"))
      .accessibilityIdentifier("dispatched-by")
    }
  }
}
