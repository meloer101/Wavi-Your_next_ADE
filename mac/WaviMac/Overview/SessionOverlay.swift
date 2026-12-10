// 会话浮层 (PRD F9 进度 · 会话浮层, v1.312 for 任务 cards; the Electron board's SessionOverlay): a session opened over
// the board, its full interactive terminal (or a GUI session's chat), centred, `min(window − 96, 1600)` ×
// `min(window − 64, 1040)`, the scrim over the whole window, sidebar included. The 48-high title bar: status glyph ·
// title · project › branch | status and time · 进入会话 · 关闭. Esc (outside the terminal, which keeps every key) and a
// click on the scrim close it. One session per overlay in this version: 并排 and dragging or resizing panes are not
// built.
import SwiftUI
import WaviKit

struct SessionOverlay: View {
  let sessionId: String
  let close: () -> Void
  let enter: (String) -> Void
  @Environment(WorkspaceStore.self) private var store
  @Environment(StatusStore.self) private var status

  var body: some View {
    GeometryReader { geo in
      ZStack {
        Color.black.opacity(0.32)
          .contentShape(.rect)
          .onTapGesture(perform: close)
          .accessibilityAddTraits(.isButton)
          .accessibilityLabel(Text("关闭"))
        pane
          .frame(width: max(480, min(geo.size.width - 96, 1600)), height: max(320, min(geo.size.height - 64, 1040)))
      }
      .frame(width: geo.size.width, height: geo.size.height)
    }
    .ignoresSafeArea()
    .onExitCommand(perform: close)
    #if DEBUG
      .onAppear { SessionOverlay.shown = sessionId }
      .onDisappear { if SessionOverlay.shown == sessionId { SessionOverlay.shown = nil } }
    #endif
  }

  private var title: String {
    store.isPreview ? store.shell.row(sessionId)?.title ?? sessionId : store.session(sessionId)?.title ?? ""
  }

  /// `项目 › 分支`, the branch left out for the main checkout's empty one.
  private var place: String {
    if store.isPreview { return store.shell.group(of: sessionId)?.name ?? "" }
    let project = store.project(of: sessionId)?.name ?? ""
    guard let branch = store.worktree(of: sessionId)?.branch, !branch.isEmpty else { return project }
    return "\(project) › \(branch)"
  }

  private var agent: AgentMarkKind {
    store.isPreview
      ? store.shell.row(sessionId)?.agent ?? .claude
      : store.session(sessionId).map { AgentMarkKind($0.kind) } ?? .claude
  }

  private var pane: some View {
    let live = status.live(sessionId)
    let glyph = store.isPreview ? store.shell.row(sessionId)?.status ?? live.glyph : live.glyph
    return VStack(spacing: 0) {
      HStack(spacing: 8) {
        StatusGlyph(status: glyph)
        Text(verbatim: title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        Text(verbatim: place).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
        Spacer(minLength: 12)
        HStack(spacing: 4) {
          Text(verbatim: glyph.word)
          if let since = live.since {
            Text(verbatim: "·")
            ElapsedText(since: since)
          }
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        Button {
          enter(sessionId)
        } label: {
          HStack(spacing: 4) {
            Text("进入会话")
            Text(verbatim: "↵").foregroundStyle(.tertiary)
          }
        }
        Button(action: close) {
          Image(systemName: "xmark")
        }
        .buttonStyle(.borderless)
        .help(Text("关闭"))
        .accessibilityLabel(Text("关闭"))
      }
      .padding(.horizontal, 16)
      .frame(height: 48)
      content
    }
    .background(Color(nsColor: .sessionColumn))
    .clipShape(.rect(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
    .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: title))
  }

  @ViewBuilder
  private var content: some View {
    if store.isCLI(sessionId) {
      if let request = store.spawnRequest(sessionId) {
        TerminalPane(session: sessionId, request: request, takesFocus: false)
      } else {
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
          .task(id: sessionId) { await store.prepare(sessionId) }
      }
    } else if store.isPreview || store.session(sessionId) != nil {
      SessionDetail(sessionID: sessionId, agent: agent, inspectorOpen: false)
    } else {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

#if DEBUG
  extension SessionOverlay {
    /// The session the overlay shows, for the checks.
    @MainActor static var shown: String?
  }
#endif
