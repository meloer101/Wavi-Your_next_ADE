// 进度's batch 发送消息… (PRD F9, BatchBar.tsx): the picked sessions get the same message. The button names how many it
// reaches; it opens a box for the text that lists who gets it and who is skipped; nothing is typed into any agent before
// the confirmation that quotes the text and names every recipient (PRD §2). Then each gets it as the user's own line
// (SessionInput.submit with `user`: a CLI session through its send queue, a GUI session through its chat), a restored
// one started first; the result stays on the bar. Which sessions it reaches and the texts are WaviKit's BatchActions.
import SwiftUI
import WaviCore
import WaviKit

@MainActor
@Observable
final class OverviewBatchSend {
  /// The message box is open.
  var composing = false
  var text = ""
  /// The confirmation is up.
  var asking = false
  private(set) var sending = false
  /// `已发送给 3 个` / what did not go out, until the next send or the picks are dropped.
  var result: String?

  #if DEBUG
    /// The checks take each delivery instead of a session (`deliver`); a throw is a failure.
    static var deliverForCheck: ((_ id: String, _ text: String) async throws -> Void)?
  #endif

  var tooLong: Bool { text.utf16.count > BatchActions.maxText }

  func canSend(_ plan: BatchActions.Plan) -> Bool {
    !plan.targets.isEmpty && !text.jsTrimmed.isEmpty && !tooLong && !sending
  }

  func reset() {
    composing = false
    text = ""
    asking = false
    result = nil
  }

  /// The picked sessions as the plan sees them, in the board's order; sessions with the same title get their branch.
  static func candidates(
    _ ids: [String], tiles: [BoardTileState], store: WorkspaceStore, status: StatusStore
  ) -> [BatchActions.Candidate] {
    let picked = ids.compactMap { id in tiles.first { $0.id == id } }
    return picked.map { tile in
      let repeated = picked.filter { $0.title == tile.title }.count > 1
      let branch = store.worktree(of: tile.id)?.branch
      let title = repeated && branch?.isEmpty == false ? String(ui: "\(tile.title)（\(branch ?? "")）") : tile.title
      let state = status.state(tile.id)
      return BatchActions.Candidate(
        id: tile.id, kind: store.session(tile.id)?.kind ?? tile.agent.kind, title: title,
        status: state?.status ?? tile.status.agentStatus, phase: state?.phase)
    }
  }

  /// After the confirmation: the result goes on the bar, and the box closes when all went out.
  func send(_ plan: BatchActions.Plan, deliver: @escaping @Sendable @MainActor (String, String) async throws -> Void)
    async
  {
    guard canSend(plan) else { return }
    let text = text
    sending = true
    result = nil
    // Every target at once, each on its own queue; the failures in the board's order, as the confirmation listed them.
    let runs = plan.targets.map { target in
      (
        target,
        Task { @MainActor () -> String? in
          do {
            try await deliver(target.id, text)
            return nil
          } catch {
            return (error as? SendRefused)?.reason ?? "\(error)"
          }
        }
      )
    }
    var failures: [BatchActions.Failure] = []
    for (target, run) in runs {
      if let message = await run.value { failures.append(BatchActions.Failure(title: target.title, message: message)) }
    }
    sending = false
    result = BatchActions.sendResultText(
      done: plan.targets.count - failures.count, failures: failures, lang: AppLang.lang)
    if failures.isEmpty {
      composing = false
      self.text = ""
    }
  }

  /// One session's copy: a restored one starts first (resuming its conversation, agent-up.ts `ensureAgentUp`), then
  /// the text goes in as the user's own line (a leader's turn it starts is theirs, PRD F21 v1.198).
  static func deliver(
    _ id: String, _ text: String, store: WorkspaceStore, terminals: Terminals, guis: GuiSessions, status: StatusStore
  ) async throws {
    #if DEBUG
      if let deliverForCheck { return try await deliverForCheck(id, text) }
    #endif
    if store.session(id)?.gui != true {
      let phase = status.state(id)?.phase
      if phase == nil || phase == .notStarted || phase == .starting {
        if phase != .starting {
          await SessionDriver(store: store, terminals: terminals, guis: guis).startEagerly(id, gui: false)
        }
        guard await SessionInput.whenAgentReady(id, status: status) else {
          throw SendRefused(reason: String(ui: "agent 没有在 30 秒内启动"))
        }
      }
    }
    try await SessionInput(store: store, terminals: terminals, guis: guis).submit(id, text, user: true)
  }
}

extension AgentMarkKind {
  /// The agent a card's mark stands for (a preview card has no session to ask).
  fileprivate var kind: AgentKind {
    switch self {
    case .claude: .agent(.claude)
    case .codex: .agent(.codex)
    case .gemini: .agent(.gemini)
    case .other(let agent): .agent(agent)
    case .shell: .shell
    }
  }
}

extension SessionStatus {
  /// A card's column as the session's own status (a preview card has no live state).
  fileprivate var agentStatus: WaviKit.SessionStatus {
    switch self {
    case .waiting: .needsYou
    case .running: .running
    case .done: .doneUnread
    case .idle: .idle
    case .error: .error
    case .exited: .exited
    }
  }
}

/// The box 发送消息… opens (BatchBar.tsx's compose): the message, who gets it and who is skipped, 取消 and
/// 发送给 N 个… (⌘↵), which asks first.
struct BatchSendBox: View {
  @Bindable var batch: OverviewBatchSend
  let plan: BatchActions.Plan
  /// Esc or 取消: the keyboard goes back to the board.
  let close: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    let lang = AppLang.lang
    VStack(alignment: .leading, spacing: 8) {
      TextEditor(text: $batch.text)
        .font(.system(size: 13))
        .scrollContentBackground(.hidden)
        .focused($focused)
        .frame(height: 44)
        .padding(4)
        .background(BoardTileStyle.fill, in: .rect(cornerRadius: 6))
        .overlay(alignment: .topLeading) {
          if batch.text.isEmpty {
            Text("发给选中的每个 agent 的同一段话")
              .font(.system(size: 13))
              .foregroundStyle(.tertiary)
              .padding(.horizontal, 9)
              .padding(.vertical, 4)
              .allowsHitTesting(false)
          }
        }
        .accessibilityLabel(Text("要发送的消息"))
        .onKeyPress(.escape) {
          close()
          return .handled
        }
      HStack(spacing: 8) {
        recipients(lang)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityIdentifier("batch-recipients")
        Button("取消", action: close)
        Button(BatchActions.sendLabel(plan.targets.count, lang: lang)) { batch.asking = true }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(!batch.canSend(plan))
          .help(Text("先确认，再把这段话发给每个会话并按回车（用你自己的额度）"))
      }
    }
    .onAppear { focused = true }
  }

  private func recipients(_ lang: Lang) -> Text {
    var parts = [BatchActions.recipientsLine(plan, lang: lang)]
    if let skipped = BatchActions.skippedText(plan, lang: lang) { parts.append(skipped) }
    if batch.tooLong { parts.append(String(ui: "最多 \(BatchActions.maxText) 个字")) }
    return Text(verbatim: parts.joined(separator: " · "))
  }
}
