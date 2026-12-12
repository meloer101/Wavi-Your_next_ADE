// The GUI session screen (Figma 138A): the transcript column, centred, as wide as 设置 · 外观 · 对话宽度 sets (窄: 680, 600
// with the right panel open; 铺满 with a 24 margin each side), and
// the composer floating over its bottom, or the prompt bar while the agent waits on you (138C / 138D). A workspace
// session's chat comes from its agent (GuiSessions).
import SwiftUI

struct SessionDetail: View {
  let sessionID: String
  let agent: AgentMarkKind
  let inspectorOpen: Bool
  @Environment(ChatStore.self) private var chats
  @Environment(PromptStore.self) private var prompts
  @Environment(GuiSessions.self) private var guis
  @Environment(\.chatWidth) private var chatWidth

  private var columnWidth: CGFloat { ChatColumn.width(chatWidth, inspectorOpen: inspectorOpen) }
  private var margin: CGFloat { chatWidth == .full ? 24 : 0 }

  var body: some View {
    ScrollView {
      // One view per session (`id`): view state such as an open step summary stays with its session.
      TranscriptView(sessionID: sessionID, session: chats.session(sessionID))
        .id(sessionID)
        .frame(maxWidth: columnWidth)
        .padding(.horizontal, margin)
        .padding(.top, 24)
        .padding(.bottom, 120)
        .frame(maxWidth: .infinity)
    }
    .defaultScrollAnchor(.bottom, for: .sizeChanges)
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 8) {
        // Dispatch's confirm bar and held messages (PRD F21), over the composer.
        DispatchBars(session: sessionID, agent: agent)
          .id(sessionID)
        // Figma 138C / 138D: while the agent waits on you, its card takes the composer's place (PromptBar/).
        if let prompt = prompts.prompt(sessionID) {
          PromptCard(sessionID: sessionID, prompt: prompt, agent: agent)
            .id("\(sessionID) \(prompt.id)")
        } else {
          // One editor per session (`id`): its undo history and an input method's composition never cross to another.
          ComposerView(sessionID: sessionID, agent: agent)
            .id(sessionID)
        }
      }
      .frame(maxWidth: columnWidth)
      .padding(.horizontal, margin)
      // 16 above the window's bottom edge, as the composer in 138A (y 804–884 of 900).
      .padding(.bottom, 16)
      .frame(maxWidth: .infinity)
    }
    // A workspace session's agent starts (or is reattached) when the session is shown, as GuiPane opens it.
    .task(id: sessionID) { await guis.open(sessionID) }
    // The transcript scrolls under the toolbar's glass with the soft edge a macOS 26 window gives a scroll view, which
    // the hidden toolbar background would otherwise leave hard.
    .scrollEdgeEffectStyle(.soft, for: .top)
    // Without an explicit zero minimum the split view sized this column past the window once a panel took part of it,
    // clipping the sidebar by about 17 pt (measured with the system inspector; a List-backed detail did not do it).
    .frame(minWidth: 0, maxWidth: .infinity)
  }
}
