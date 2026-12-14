// The GUI session screen (Figma 138A, 147): the transcript column, centred, as wide as 设置 · 外观 · 对话宽度 sets (窄:
// 680, 600 with the right panel open; 铺满 with a 24 margin each side), and the composer floating over its bottom,
// with the prompt bar above it while the agent waits on you (138C2 / 138D2). Scrolled up while something new came
// below, 「↓ 回到最新」 floats over the composer (147F); a picture of the session opens in the image preview over it all (147E); before the
// first message the welcome line names the project (147K). A workspace session's chat comes from its agent
// (GuiSessions).
import SwiftUI

struct SessionDetail: View {
  let sessionID: String
  let agent: AgentMarkKind
  let inspectorOpen: Bool
  @Environment(ChatStore.self) private var chats
  @Environment(PromptStore.self) private var prompts
  @Environment(GuiSessions.self) private var guis
  @Environment(\.chatWidth) private var chatWidth
  @State private var position = ScrollPosition(edge: .bottom)
  /// The transcript's foot is in view (within 48 pt, Feed.tsx `STICK_PX`).
  @State private var atBottom = true
  /// Scrolled up while something new came below (Figma 147F).
  @State private var behind = false
  @State private var image: ImagePreviewState?

  private var columnWidth: CGFloat { ChatColumn.width(chatWidth, inspectorOpen: inspectorOpen) }
  private var margin: CGFloat { chatWidth == .full ? 24 : 0 }

  var body: some View {
    let session = chats.session(sessionID)
    ScrollView {
      // One view per session (`id`): view state such as an open step summary stays with its session.
      TranscriptView(sessionID: sessionID, session: session)
        .id(sessionID)
        .frame(maxWidth: columnWidth)
        .padding(.horizontal, margin)
        .padding(.top, 24)
        .padding(.bottom, 120)
        .frame(maxWidth: .infinity)
    }
    .scrollPosition($position)
    .defaultScrollAnchor(.bottom, for: .sizeChanges)
    .onScrollGeometryChange(for: Bool.self) { geo in
      geo.contentSize.height - geo.contentOffset.y - geo.containerSize.height <= 48 + geo.contentInsets.bottom
    } action: { _, bottom in
      atBottom = bottom
      if bottom { behind = false }
    }
    .onChange(of: session.items.count) { if !atBottom { behind = true } }
    .environment(\.chatFolder, session.cwd)
    .environment(\.showImage) { image = .at($0, in: session.gallery) }
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 8) {
        if behind {
          JumpToLatest {
            behind = false
            withAnimation(.smooth) { position.scrollTo(edge: .bottom) }
          }
        }
        // Figma 147K: nothing said yet — where the work happens, over the composer.
        if session.isEmpty, let project = session.project, prompts.prompt(sessionID) == nil {
          WelcomeLine(project: project).padding(.bottom, 96)
        }
        // Dispatch over the composer (PRD F21, Figma 148H / 148I): the members strip, requests no graph draws, an
        // agent's 定时任务 to start, the reports that wait for 送进去.
        GuiDispatchBars(session: sessionID, agent: agent, chat: session)
          .id(sessionID)
        // Figma 138C2 / 138D2: while the agent waits on you, its card sits above the composer, which stays usable
        // (PromptBar/; PRD v1.324 ①, v1.327 ③).
        if let prompt = prompts.prompt(sessionID) {
          PromptCard(sessionID: sessionID, prompt: prompt, agent: agent)
            .id("\(sessionID) \(prompt.id)")
        }
        // One editor per session (`id`): its undo history and an input method's composition never cross to another.
        ComposerView(sessionID: sessionID, agent: agent)
          .id(sessionID)
          // The composer's pictures are a preview group of their own (Composer.tsx `draftGalleryOf`).
          .environment(\.showImage) { image = .at($0, in: session.draftGallery) }
      }
      .frame(maxWidth: columnWidth)
      .padding(.horizontal, margin)
      // 16 above the window's bottom edge, as the composer in 138A (y 804–884 of 900).
      .padding(.bottom, 16)
      .frame(maxWidth: .infinity)
    }
    .overlay { ImagePreviewView(state: $image) }
    // Which session's chat is on screen, for an AppKit walk of the window (the walk check).
    .background(SessionMarker(id: "session-detail \(sessionID)"))
    .onChange(of: sessionID) {
      image = nil
      behind = false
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

/// Figma 147F: 「↓ 回到最新」, a glass capsule over the composer; it never takes the composer's focus.
struct JumpToLatest: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: "arrow.down").font(.system(size: 11, weight: .semibold))
        Text("回到最新")
      }
      .font(.system(size: 12))
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .glassEffect(.regular, in: .capsule)
    .focusable(false)
  }
}
