// The GUI sessions' chats as the window shows them, one observable `ChatSession` per session, so a change to one
// session (or to one session's draft) redraws only what reads it. A workspace's GUI session is attached to its agent
// (GuiSessions); the preview's only change their view state.
import Foundation
import Observation

@MainActor
@Observable
final class ChatStore {
  /// Made on first use; the sessions themselves are observed, not this table.
  @ObservationIgnored private var sessions: [String: ChatSession]
  @ObservationIgnored private let isPreview: Bool

  /// `sessions` nil: the preview's conversations, and its sample pickers for a session without one.
  init(sessions: [String: ChatSession]? = nil) {
    isPreview = sessions == nil
    self.sessions = sessions ?? ChatSession.preview()
  }

  func session(_ id: String) -> ChatSession {
    if let session = sessions[id] { return session }
    let session = isPreview ? ChatSession.empty() : Self.blank()
    session.owner = id
    sessions[id] = session
    return session
  }

  /// A workspace GUI session's chat, driven by `backend`: no pickers until its agent lists them.
  func attach(_ id: String, backend: any ChatBackend) -> ChatSession {
    let session = session(id)
    if session.backend == nil {
      // The pickers of the agent it ran before (Figma 147K), if any.
      session.picks = Self.noPicks
      session.models = []
      session.efforts = []
    }
    session.backend = backend
    return session
  }

  private static let noPicks = PicksState(model: "", effort: "", mode: .ask)

  /// A session whose agent has listed nothing yet: empty, no pickers.
  private static func blank() -> ChatSession {
    let session = ChatSession(items: [], busy: false, picks: noPicks, models: [], efforts: [])
    session.modes = []
    return session
  }

  /// The session was closed: its chat goes with it.
  func forget(_ id: String) { sessions[id] = nil }
}
