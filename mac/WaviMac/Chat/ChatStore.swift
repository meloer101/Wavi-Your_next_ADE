// The GUI sessions' chats as the window shows them: each session's transcript, its running turn and its composer draft.
// The draft (text and attachments) stays with its session while you switch (src/renderer/composer/drafts.ts and the GUI
// store's attachments; kept in memory here until the workspace file is wired). Sending appends your message; no agent
// runs until the GUI drivers arrive.
import Foundation
import Observation

@MainActor
@Observable
final class ChatStore {
  private var sessions: [String: ChatSessionState]

  init(sessions: [String: ChatSessionState] = ChatSessionState.preview) {
    self.sessions = sessions
  }

  func session(_ id: String) -> ChatSessionState { sessions[id] ?? .empty }

  func update(_ id: String, _ change: (inout ChatSessionState) -> Void) {
    var session = session(id)
    change(&session)
    sessions[id] = session
  }

  /// Sends the draft: your message joins the transcript and the composer empties. Nothing when there is nothing to send.
  func send(_ id: String) {
    update(id) { session in
      guard !session.draft.isEmpty else { return }
      let text = session.draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
      let files = session.draft.attachments.map(\.path)
      session.items.append(.user(id: UUID().uuidString, text: text, files: files))
      session.draft = DraftState()
    }
  }

  /// Stops the running turn; nothing when none runs.
  func stop(_ id: String) {
    update(id) { $0.busy = false }
  }

  /// Your last message's text, to edit again.
  func lastMessage(_ id: String) -> String? {
    for case .user(_, let text, _) in session(id).items.reversed() where !text.isEmpty { return text }
    return nil
  }

  /// Adds files to the draft, each path once.
  func attach(_ id: String, _ attachments: [AttachmentState]) {
    update(id) { session in
      for attachment in attachments where !session.draft.attachments.contains(where: { $0.path == attachment.path }) {
        session.draft.attachments.append(attachment)
      }
    }
  }

  func detach(_ id: String, _ attachment: AttachmentState) {
    update(id) { $0.draft.attachments.removeAll { $0.id == attachment.id } }
  }
}
