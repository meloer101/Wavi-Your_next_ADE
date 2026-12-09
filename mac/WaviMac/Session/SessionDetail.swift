// The GUI session screen (Figma 138A): the transcript column, 680 wide and centred (600 with the right panel open), and
// the composer floating over its bottom.
import SwiftUI

struct SessionDetail: View {
  let sessionID: String
  let agent: AgentMarkKind
  let inspectorOpen: Bool
  @Environment(ChatStore.self) private var chats

  private var columnWidth: CGFloat { inspectorOpen ? 600 : 680 }

  var body: some View {
    ScrollView {
      // One view per session (`id`): view state such as an open step summary stays with its session.
      TranscriptView(session: chats.session(sessionID))
        .id(sessionID)
        .frame(maxWidth: columnWidth)
        .padding(.top, 24)
        .padding(.bottom, 120)
        .frame(maxWidth: .infinity)
    }
    .defaultScrollAnchor(.bottom, for: .sizeChanges)
    .safeAreaInset(edge: .bottom) {
      // One editor per session (`id`): its undo history and an input method's composition never cross to another.
      ComposerView(sessionID: sessionID, agent: agent)
        .id(sessionID)
        .frame(maxWidth: columnWidth)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }
    // Without an explicit zero minimum the split view sized this column past the window once a panel took part of it,
    // clipping the sidebar by about 17 pt (measured with the system inspector; a List-backed detail did not do it).
    .frame(minWidth: 0, maxWidth: .infinity)
  }
}
