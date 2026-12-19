// The GUI session screen (Figma 138A, 147): the transcript column, centred, as wide as 设置 · 外观 · 对话宽度 sets (窄:
// 680, 600 with the right panel open; 铺满 with a 24 margin each side), and the composer floating over its bottom,
// with the prompt bar above it while the agent waits on you (138C2 / 138D2). Scrolled up while something new came
// below, 「↓ 回到最新」 floats over the composer (147F); a picture of the session opens in the image preview over it all (147E); before the
// first message the welcome line names the project (147K). A workspace session's chat comes from its agent
// (GuiSessions). The session screen keeps a chat it showed lately off screen (SplitArea, `shown` false): it draws
// nothing, takes no clicks, keys or focus (the composer's editor leaves the window, a prompt's card is not made),
// and its transcript stops following the session once that changes, until the chat is shown again (ChatHold).
import AppKit
import SwiftUI

struct SessionDetail: View {
  let sessionID: String
  let agent: AgentMarkKind
  let inspectorOpen: Bool
  /// False while the session screen keeps this chat off screen (SplitArea).
  var shown = true
  @Environment(ChatStore.self) private var chats
  @Environment(PromptStore.self) private var prompts
  @Environment(GuiSessions.self) private var guis
  @Environment(\.chatWidth) private var chatWidth
  @State private var position = ScrollPosition(edge: .bottom)
  /// The transcript's foot is in view (within 48 pt, Feed.tsx `STICK_PX`).
  @State private var atBottom = true
  /// Scrolled up while something new came below (Figma 147F).
  @State private var behind = false
  /// Scrolled by hand since it was last at its foot: shown again it stays where it was left; otherwise it comes back
  /// at its foot, as a chat made anew for each showing did (one whose items came after it appeared sits at its top).
  @State private var scrolledAway = false
  @State private var image: ImagePreviewState?
  /// What the chat holds off screen. Made once it is on screen: a class instance as `@State`'s initial value would
  /// differ every time the session screen makes this view, and run it again each time.
  @State private var hold: ChatHold?

  private var columnWidth: CGFloat { ChatColumn.width(chatWidth, inspectorOpen: inspectorOpen) }
  private var margin: CGFloat { chatWidth == .full ? 24 : 0 }

  /// The hold as of this drawing: off screen marked, and shown again, the transcript woken if it ran meanwhile.
  private func held() -> ChatHold? {
    guard let hold else { return nil }
    if hold.screen.shown != shown { hold.screen.shown = shown }
    if shown, hold.off {
      hold.off = false
      hold.count = nil
      hold.welcome = nil
      if hold.ran {
        hold.ran = false
        hold.drawn = nil
        hold.wakes += 1
      }
    } else if !shown {
      hold.off = true
    }
    return hold
  }

  /// The transcript's length to follow: its own on screen, the one it had when it went off screen while it is off.
  private func count(_ session: ChatSession, _ hold: ChatHold?) -> Int {
    guard let hold, hold.off else { return session.items.count }
    if let count = hold.count { return count }
    let count = session.items.count
    hold.count = count
    return count
  }

  /// Figma 147K's welcome line is up: nothing said yet, a project, no card. Off screen, as it was when the chat went
  /// (reading the session's items there would run this view on every change of them).
  private func welcome(_ session: ChatSession, _ hold: ChatHold?) -> Bool {
    if let hold, hold.off, let welcome = hold.welcome { return welcome }
    let welcome = session.isEmpty && session.project != nil && prompts.prompt(sessionID) == nil
    if let hold, hold.off { hold.welcome = welcome }
    return welcome
  }

  var body: some View {
    #if DEBUG
      let _ = SwitchCounts.note(.chat)
    #endif
    let session = chats.session(sessionID)
    let hold = held()
    ScrollView {
      // One view per session (`id`): view state such as an open step summary stays with its session.
      TranscriptView(sessionID: sessionID, session: session, hold: hold, wakes: hold?.wakes ?? 0)
        .id(sessionID)
        .frame(maxWidth: columnWidth)
        .padding(.horizontal, margin)
        .padding(.top, 24)
        .padding(.bottom, 120)
        .frame(maxWidth: .infinity)
    }
    .scrollPosition($position)
    .defaultScrollAnchor(.bottom, for: .sizeChanges)
    .onScrollGeometryChange(for: Foot.self) { geo in
      Foot(
        atBottom: geo.contentSize.height - geo.contentOffset.y - geo.containerSize.height
          <= 48 + geo.contentInsets.bottom,
        fits: geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom <= geo.containerSize.height,
        height: geo.contentSize.height)
    } action: { old, foot in
      atBottom = foot.atBottom
      if foot.atBottom {
        behind = false
        scrolledAway = false
      } else if old.fits, foot.height > old.height, !scrolledAway {
        // A transcript that fit grew past the view (many items at once: a long session read back after the chat
        // appeared), which the size-change anchor does not follow: it goes to its latest message now, as a chat opens
        // a long conversation, instead of staying at its top until it is shown again and then scrolling in that
        // switch's own update (ROADMAP P14). Scrolled away by hand, it stays.
        position.scrollTo(edge: .bottom)
      }
    }
    .onScrollPhaseChange { _, phase in if phase == .interacting { scrolledAway = true } }
    .onChange(of: count(session, hold)) { if !atBottom { behind = true } }
    // A message sent brings the chat to its foot even when it was scrolled up, so the message and the reply under it are
    // in view. At once, not animated: the bubble's own flight from the composer (UserMessage `land`) is the motion.
    .onChange(of: session.sends) {
      behind = false
      scrolledAway = false
      position.scrollTo(edge: .bottom)
    }
    .environment(\.chatFolder, session.cwd)
    .environment(\.showImage, hold?.showImage ?? ImageShower { image = .at($0, in: session.gallery) })
    // Figma 147K's welcome line, nothing said yet: in the middle of the empty chat, both ways (the author, 2026-12-17).
    .overlay {
      if welcome(session, hold) {
        WelcomeLine(session: session).padding(.horizontal, margin)
      }
    }
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 8) {
        if behind {
          JumpToLatest {
            behind = false
            withAnimation(.smooth) { position.scrollTo(edge: .bottom) }
          }
        }
        // Dispatch over the composer (PRD F21, Figma 148H / 148I): the members strip, requests no graph draws, an
        // agent's 定时任务 to start, the reports that wait for 送进去.
        GuiDispatchBars(session: sessionID, agent: agent, chat: session, hold: hold, wakes: hold?.wakes ?? 0)
          .id(sessionID)
        // Figma 138C2 / 138D2: while the agent waits on you, its card sits above the composer, which stays usable
        // (PromptBar/; PRD v1.324 ①, v1.327 ③). Only on screen: its keys must never answer a chat kept off it.
        if shown, let prompt = prompts.prompt(sessionID) {
          PromptCard(sessionID: sessionID, prompt: prompt, agent: agent)
            .id("\(sessionID) \(prompt.id)")
        }
        // One editor per session (`id`): its undo history and an input method's composition never cross to another.
        ComposerView(sessionID: sessionID, agent: agent)
          .id(sessionID)
          // Off screen its editor leaves the window (ComposerEditor).
          .environment(\.sessionShown, shown)
          // The composer's pictures are a preview group of their own (Composer.tsx `draftGalleryOf`).
          .environment(\.showImage, hold?.showDraft ?? ImageShower { image = .at($0, in: session.draftGallery) })
      }
      .frame(maxWidth: columnWidth)
      .padding(.horizontal, margin)
      // 16 above the window's bottom edge, as the composer in 138A (y 804–884 of 900).
      .padding(.bottom, 16)
      .frame(maxWidth: .infinity)
    }
    .overlay {
      if shown { ImagePreviewView(state: $image) }
    }
    // Which session's chat is on screen, for an AppKit walk of the window (the walk check).
    .background {
      if shown { SessionMarker(id: "session-detail \(sessionID)") }
    }
    .onChange(of: sessionID) {
      image = nil
      behind = false
    }
    // Off screen its picture closes; shown again it is at its foot unless it was scrolled away by hand: as when the
    // chat was made anew for each showing.
    .onChange(of: shown) {
      if !shown, image != nil { image = nil }
      if shown, !scrolledAway, !atBottom { position.scrollTo(edge: .bottom) }
    }
    .onAppear {
      guard self.hold == nil else { return }
      let session = chats.session(sessionID)
      self.hold = ChatHold(
        showImage: ImageShower { image = .at($0, in: session.gallery) },
        showDraft: ImageShower { image = .at($0, in: session.draftGallery) })
    }
    // A workspace session's agent starts (or is reattached) when the session is shown, as GuiPane opens it.
    .task(id: shown ? sessionID : "") { if shown { await guis.open(sessionID) } }
    // The transcript scrolls under the toolbar's glass with the soft edge a macOS 26 window gives a scroll view, which
    // the hidden toolbar background would otherwise leave hard.
    .scrollEdgeEffectStyle(.soft, for: .top)
    // Without an explicit zero minimum the split view sized this column past the window once a panel took part of it,
    // clipping the sidebar by about 17 pt (measured with the system inspector; a List-backed detail did not do it).
    .frame(minWidth: 0, maxWidth: .infinity)
    // Kept off screen: nothing drawn, nothing to click or read, and no Tab stop: the composer's editor leaves the
    // window, a message's edit field is disabled (ChatScreen); with Full Keyboard Access, where every button and
    // selectable line is a Tab stop, the whole chat is disabled (every control redraws then, so only then).
    .environment(hold?.screen)
    .opacity(shown ? 1 : 0)
    .allowsHitTesting(shown)
    .accessibilityHidden(!shown)
    .disabled(!shown && NSApp.isFullKeyboardAccessEnabled)
  }
}

/// Where a chat's transcript is scrolled (SessionDetail): at its foot, whether it fits the view (nothing to scroll), and
/// how tall it is.
private struct Foot: Equatable {
  var atBottom: Bool
  var fits: Bool
  var height: CGFloat
}

extension EnvironmentValues {
  /// The chat a composer writes to is on screen: false in a chat the session screen keeps off screen (SessionDetail).
  @Entry var sessionShown = true
}

/// Whether a chat is on screen, for the few views of it that must change when it leaves (a message's edit field). One
/// object for the chat's life in its environment: flipping `shown` runs only the views that read it, where a value in
/// the environment would run through every view of the chat.
@MainActor
@Observable
final class ChatScreen {
  var shown = true
}

/// What a chat kept off screen holds (SessionDetail, TranscriptView), and what the chat hands down that must stay the
/// same object across its drawings. Not observed: setting it draws nothing again.
@MainActor
final class ChatHold {
  /// The image preview on a picture of the transcript, and on one of the composer's own (`showImage`).
  let showImage: ImageShower
  let showDraft: ImageShower
  /// Whether the chat is on screen, for the views that read it (ChatScreen).
  let screen = ChatScreen()
  /// The chat is off screen.
  var off = false
  /// What the transcript drew when it first ran off screen; set, it draws that and no longer follows the session.
  var drawn: TranscriptDrawn?
  /// Something of the chat ran off screen (its transcript, a dispatch graph in it, its dispatch bars) and holds what it
  /// drew then.
  var ran = false
  /// Bumped when the chat is shown again after something of it ran off screen, so its transcript, dispatch graphs and
  /// dispatch bars run once more and follow again.
  var wakes = 0
  /// The transcript's length when the chat went off screen, and whether its welcome line was up.
  var count: Int?
  var welcome: Bool?

  init(showImage: ImageShower, showDraft: ImageShower) {
    self.showImage = showImage
    self.showDraft = showDraft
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
    .buttonStyle(.stateChip)
    .glassEffect(.regular, in: .capsule)
    .focusable(false)
  }
}
