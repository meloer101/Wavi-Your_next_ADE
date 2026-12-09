// The GUI sessions' chats as the window shows them, one observable `ChatSession` per session, so a change to one
// session (or to one session's draft) redraws only what reads it. Sending appends your message; no agent runs until the
// GUI drivers arrive.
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
    sessions[id] = session
    return session
  }
}
