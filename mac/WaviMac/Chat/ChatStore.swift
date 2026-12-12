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

  init(sessions: [String: ChatSession] = ChatSession.preview()) {
    self.sessions = sessions
  }

  func session(_ id: String) -> ChatSession {
    if let session = sessions[id] { return session }
    let session = ChatSession.empty()
    session.owner = id
    sessions[id] = session
    return session
  }

  /// A workspace GUI session's chat, driven by `backend`: no pickers until its agent lists them.
  func attach(_ id: String, backend: any ChatBackend) -> ChatSession {
    let blank = PicksState(model: "", effort: "", mode: .ask)
    let session =
      sessions[id] ?? ChatSession(items: [], busy: false, picks: blank, models: [], efforts: [], contextUsed: 0)
    if session.backend == nil {
      // Drawn before its agent was attached (`session(_:)`'s placeholder pickers).
      session.picks = blank
      session.models = []
      session.efforts = []
    }
    session.backend = backend
    session.owner = id
    sessions[id] = session
    return session
  }

  /// The session was closed: its chat goes with it.
  func forget(_ id: String) { sessions[id] = nil }
}
