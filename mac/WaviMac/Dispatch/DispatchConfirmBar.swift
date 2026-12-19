// Under a dispatcher (PRD F21 确认, Figma 139M `2370:22637`): the sessions its `wavi run` / `wavi adopt` asked for,
// waiting for 开始 (DispatchStrip.tsx). A head row (the dispatcher's mark, 想开 N 个会话, 基于 <branch>, the uncommitted
// note, 拒绝 and 开始 N 个 ⌘↵), then a row per request (its agent, title, branch, the task's first line); a row opens
// to the whole task. Then the messages that wait for 送进去 (HeldReportsStrip.tsx).
import SwiftUI
import WaviKit

struct DispatchConfirmBar: View {
  let session: String
  /// The dispatcher's agent mark.
  let agent: AgentMarkKind
  /// Only these requests (by call id): a GUI dispatcher's that no graph in its chat draws.
  var only: Set<String>?
  @Environment(DispatchHub.self) private var hub
  @State private var open: String?

  var body: some View {
    let waiting = hub.confirms.filter { $0.parentId == session && (only?.contains($0.callId) ?? true) }
    if !waiting.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        header(waiting)
        ForEach(waiting, id: \.callId) { row($0) }
      }
      .font(.system(size: 13))
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(Color(nsColor: .quinarySystemFill), in: .rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
      .accessibilityElement(children: .contain)
      #if DEBUG
        .onAppear { Self.drawn[session] = waiting.count }
        .onChange(of: waiting.count) { Self.drawn[session] = $1 }
        .onDisappear { Self.drawn[session] = nil }
      #endif
    }
  }

  #if DEBUG
    /// The bars on screen, by dispatcher: how many requests each shows (what DispatchCheck reads).
    static var drawn: [String: Int] = [:]
  #endif

  private func header(_ waiting: [PendingStart]) -> some View {
    let starts = waiting.compactMap { c -> (base: String, uncommitted: Bool, plan: PendingStart.Plan)? in
      if case .start(_, let base, let uncommitted, let plan) = c { return (base, uncommitted, plan) }
      return nil
    }
    let head = Dispatch.confirmHead(starts: starts.count, adopts: waiting.count - starts.count, lang: hub.lang)
    let uncommitted = starts.contains { $0.uncommitted && $0.plan.item.base == WaviBase.head.rawValue }
    return HStack(spacing: 8) {
      AgentMark(agent: agent, size: 16)
      Text(verbatim: head)
        .fontWeight(.semibold)
        .lineLimit(1)
        .frame(width: 176, alignment: .leading)
      Group {
        if let base = starts.first?.base {
          Text("基于 \(base)").lineLimit(1).truncationMode(.middle)
        }
      }
      .foregroundStyle(.secondary)
      .frame(width: 200, alignment: .leading)
      Group {
        if uncommitted { Text("未提交的改动不会带到新的 worktree 里").lineLimit(1).truncationMode(.tail) }
      }
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      Button("拒绝") { hub.decide(parent: session, go: false) }
      Button {
        hub.decide(parent: session, go: true)
      } label: {
        HStack(spacing: 6) {
          Text("开始 \(waiting.count) 个")
          Text(verbatim: "⌘↵").opacity(0.7)
        }
      }
      .buttonStyle(.borderedProminent)
      .keyboardShortcut(.return, modifiers: .command)
    }
    // Regular push buttons, 24 high (139M), in a 32-high row.
    .frame(height: 32)
  }

  private func row(_ pending: PendingStart) -> some View {
    let shown = pending.shown
    let expanded = open == pending.callId
    let firstLine = shown.task.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
    return VStack(alignment: .leading, spacing: 0) {
      Button {
        open = expanded ? nil : pending.callId
      } label: {
        HStack(spacing: 8) {
          AgentMark(agent: AgentMarkKind(.agent(shown.agent)), size: 16)
          Group {
            if pending.isAdopt { Text("接管 \(shown.title)") } else { Text(verbatim: shown.title) }
          }
          .lineLimit(1)
          .frame(width: 176, alignment: .leading)
          Group {
            if shown.branch.isEmpty {
              Text("当前改动的快照").font(.system(size: 13))
            } else {
              Text(verbatim: shown.branch).font(.system(size: 12).monospaced())
            }
          }
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(width: 200, alignment: .leading)
          Text(verbatim: shown.model.map { "\($0) · \(firstLine)" } ?? String(firstLine))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 28)
        .contentShape(.rect)
      }
      .buttonStyle(.stateLine)
      .accessibilityAddTraits(expanded ? .isSelected : [])
      if expanded {
        Text(verbatim: shown.task)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .padding(.leading, 24)
          .padding(.bottom, 6)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

/// Dispatch messages Wavi could not put in without typing: they wait under the session for the user's 送进去, which
/// sends them as one message the user chose to send.
struct HeldMessagesBar: View {
  let session: String
  /// The titles after the count (a terminal's bar); a GUI chat's names only how many (Figma 148I).
  var titles = true
  @Environment(DispatchHub.self) private var hub
  @State private var busy = false
  /// Why the last 送进去 did not go in.
  @State private var failure: String?

  var body: some View {
    if let items = hub.held[session], !items.isEmpty {
      let titles = items.map { item -> String in
        switch item {
        case .report(let report): "「\(report.title)」"
        case .message(_, let title, _): "「\(title)」"
        }
      }.joined(separator: "、")
      let reports = items.allSatisfy { if case .report = $0 { true } else { false } }
      HStack(spacing: 8) {
        Image(systemName: "tray")
          .frame(width: 16, height: 16)
        Group {
          if let failure {
            Text(verbatim: failure)
          } else if !self.titles {
            if reports { Text("\(items.count) 份派活报告还没送进去") } else { Text("\(items.count) 条派活消息还没送进去") }
          } else if reports {
            Text("\(items.count) 份派活报告还没送进去：\(titles)")
          } else {
            Text("\(items.count) 条派活消息还没送进去：\(titles)")
          }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        Button("送进去") {
          busy = true
          Task {
            failure = await hub.sendHeld(session)
            busy = false
          }
        }
        .help(Text("作为一条消息发给这个会话里的 agent"))
        .disabled(busy)
      }
      .font(.system(size: 13))
      .controlSize(.small)
      .padding(.horizontal, 12)
      .frame(height: 40)
      .background(Color(nsColor: .quinarySystemFill), in: .rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
  }
}

/// The bars dispatch puts under a session (its confirm bar, an agent's 定时任务 to start, then what waits for 送进去), 8 pt
/// apart: one call site.
struct DispatchBars: View {
  let session: String
  let agent: AgentMarkKind
  @Environment(DispatchHub.self) private var hub

  var body: some View {
    if hub.confirms.contains(where: { $0.parentId == session }) || !(hub.held[session]?.isEmpty ?? true)
      || hub.scheduleRequests.contains(where: { $0.sessionId == session })
    {
      VStack(spacing: 8) {
        DispatchConfirmBar(session: session, agent: agent)
        ScheduleConfirmBar(session: session)
        HeldMessagesBar(session: session)
      }
    }
  }
}

#if DEBUG
  extension DispatchHub {
    /// `-WaviPreview -WaviDispatchPreview`: Figma 139M's three requests under the preview's Codex session `tabs`.
    static var previewConfirms: [PendingStart] {
      let rows: [(CliAgent, String, String, String)] = [
        (.claude, "OAuth 回调", "wavi/oauth-callback", "把 /auth/callback 改成 PKCE，补 state 校验和过期处理"),
        (.codex, "限流中间件", "wavi/rate-limit", "给 /api/login 加每 IP 每分钟 10 次的限流，超限返回 429"),
        (.claude, "登录页文案", "wavi/login-copy", "登录页错误提示统一成一句话，去掉技术细节"),
      ]
      let root = "/Users/jacob/code/terminal-reborn"
      return rows.enumerated().map { n, row in
        var plan = Dispatch.planChild(
          item: PendingStart.Item(agent: row.0, task: row.3, title: row.1, model: nil, base: .head, gui: false),
          root: root, base: "main", from: root, prefix: "wavi", branches: [],
          worktreesDir: "/Users/jacob/.tr/worktrees/terminal-reborn", takenFolders: [], prepare: false,
          random: { 0.5 })
        plan.branch = row.2
        return .start(
          PendingStart.Ids(callId: "preview-\(n)", parentId: "tabs", childId: "s-preview-\(n)"), base: "main",
          uncommitted: true, plan: plan)
      }
    }
  }
#endif
