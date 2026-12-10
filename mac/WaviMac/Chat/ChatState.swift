// View state of a GUI session (PRD F23, Figma 138A): the transcript items and the composer's draft. Plain values shaped
// after src/shared/transcript-chat.ts (`ChatItem`) and src/shared/gui-chat.ts (`GuiState`): a workspace's GUI session
// gets them from its GuiSession (Gui/GuiChatMap.swift) and sends through it; the preview's come from PreviewData.
import Foundation
import Observation

/// A tool call's state (`ToolState`).
enum ToolCallState {
  case running
  case ok
  case error
}

/// One task of an agent's task list (`ChatTodo`).
struct TodoState: Hashable {
  enum Status {
    case pending
    case inProgress
    case completed
  }

  let text: String
  let status: Status
}

/// One file's change (`FileDiff`): its lines as git prints them (` ` / `+` / `-` first), and the counts of the change.
struct FileDiffState: Hashable {
  let path: String
  let lines: [String]
  let added: Int
  let removed: Int
}

/// One transcript item (`ChatItem`, the kinds the GUI session draws).
enum ChatItemState: Identifiable {
  /// Your message; `files` are the files sent with it, shown as chips over the bubble.
  case user(id: String, text: String, files: [String])
  /// The agent's words (Markdown).
  case text(id: String, text: AgentText)
  case thinking(id: String, text: String, seconds: Int?)
  /// A tool call: `name` is the agent's tool name, `arg` the one thing worth showing after the verb.
  case tool(
    id: String, name: String, arg: String, state: ToolCallState, diff: FileDiffState? = nil, todos: [TodoState]? = nil)
  case system(id: String, text: String)

  var id: String {
    switch self {
    case .user(let id, _, _), .text(let id, _), .thinking(let id, _, _), .tool(let id, _, _, _, _, _),
      .system(let id, _):
      id
    }
  }
}

/// The agent's words, parsed once when the item is made: Markdown's inline styles (emphasis, `code`, links).
struct AgentText {
  let markdown: String
  let attributed: AttributedString

  init(_ markdown: String) {
    self.markdown = markdown
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    attributed = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
  }
}

/// A file or picture waiting in the composer, sent with the next message.
struct AttachmentState: Identifiable, Hashable {
  let id = UUID()
  /// The file's path; a pasted picture is saved to a file of Wavi's own first (`PastedImages`).
  let path: String
  /// A picture pasted as data: its file is Wavi's, removed when you take it out before sending.
  var pasted = false
  /// A picture, drawn as a thumbnail; told by the file's extension, as src/shared/transcript-chat.ts `IMAGE_FILE`.
  var image: Bool { Self.imageExtensions.contains((path as NSString).pathExtension.lowercased()) }

  var name: String { (path as NSString).lastPathComponent }

  private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]
}

/// What the composer holds for one session: kept while you switch sessions (src/renderer/composer/drafts.ts).
struct DraftState {
  var text = ""
  var attachments: [AttachmentState] = []

  var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty }
}

/// The composer's pickers (`GuiPicks`): model, reasoning effort and mode (a permission level or plan).
struct PicksState: Equatable {
  var model: String
  var effort: String
  var mode: ModeChoice
}

/// The 模式 picker's choices (`GUI_PERMISSIONS` and plan).
enum ModeChoice: String, CaseIterable, Identifiable {
  case ask
  case acceptEdits = "accept-edits"
  case auto
  case fullAccess = "full-access"
  case plan

  var id: Self { self }

  var title: LocalizedStringResource {
    switch self {
    case .ask: "询问"
    case .acceptEdits: "接受编辑"
    case .auto: "自动"
    case .fullAccess: "完全访问"
    case .plan: "计划"
    }
  }

  /// Figma 65: each mode's mark, on the button and in its list.
  var symbol: String {
    switch self {
    case .ask: "shield"
    case .acceptEdits: "pencil"
    case .auto: "checkmark.shield"
    case .fullAccess: "exclamationmark.shield"
    case .plan: "checklist"
    }
  }
}

/// One option of a picker, as the agent lists it (`GuiConfigOption.values`); its label is the agent's.
struct PickOption: Identifiable, Hashable {
  let value: String
  let label: String

  var id: String { value }
}

/// What a chat's composer reaches: the session's agent (GuiSessions' GuiSession).
@MainActor
protocol ChatBackend: AnyObject {
  func send(_ text: String, attachments: [String])
  /// Interrupts the running turn.
  func stop()
  func choose(model: String)
  func choose(effort: String)
  func choose(mode: ModeChoice)
}

/// One GUI session's chat. Observed property by property, so typing (the draft) redraws the composer only, not the
/// transcript.
@MainActor
@Observable
final class ChatSession {
  var items: [ChatItemState] {
    didSet { blockCache = nil }
  }
  /// A turn is running: the composer shows stop instead of send.
  var busy: Bool {
    didSet { if busy != oldValue { blockCache = nil } }
  }
  /// The transcript's blocks, worked out once per change of the items or of `busy`, not on every draw.
  @ObservationIgnored private var blockCache: [TranscriptBlock]?
  var picks: PicksState
  /// The models the agent offers (its `model` config option).
  var models: [PickOption]
  /// The reasoning efforts it offers (its `thought_level` option), by value.
  var efforts: [String]
  /// The 模式 choices the agent offers (its permission levels, and 计划 when it has a plan mode).
  var modes: [ModeChoice] = ModeChoice.allCases
  /// Share of the context window used, 0…1.
  var contextUsed: Double
  /// What the composer holds: kept while you switch sessions (src/renderer/composer/drafts.ts; in memory until the
  /// workspace file is wired).
  var draft = DraftState()
  /// The session's agent (Gui/GuiSessions): sends, stops and picks go to it; without one (the preview) they only
  /// change this view state.
  @ObservationIgnored weak var backend: (any ChatBackend)?

  init(
    items: [ChatItemState], busy: Bool, picks: PicksState, models: [PickOption], efforts: [String], contextUsed: Double
  ) {
    self.items = items
    self.busy = busy
    self.picks = picks
    self.models = models
    self.efforts = efforts
    self.contextUsed = contextUsed
  }

  /// The transcript's blocks (model.ts `buildFeed`); reading it observes `items` and `busy`.
  var blocks: [TranscriptBlock] {
    let items = items
    let busy = busy
    if let blockCache { return blockCache }
    let blocks = TranscriptBlock.blocks(of: items, busy: busy)
    blockCache = blocks
    return blocks
  }

  /// Sends the draft and empties the composer; nothing when there is nothing to send. To the agent when there is one
  /// (its echo puts the message in the transcript; while a turn runs it waits in the queue, ChatPane `willQueue`);
  /// the preview appends it at once.
  func send() {
    guard !draft.isEmpty else { return }
    let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let files = draft.attachments.map(\.path)
    if let backend {
      backend.send(text, attachments: files)
    } else {
      items.append(.user(id: UUID().uuidString, text: text, files: files))
    }
    draft = DraftState()
  }

  /// Stops the running turn; nothing when none runs.
  func stop() {
    if let backend { backend.stop() } else { busy = false }
  }

  /// A picker under the composer: shown at once, then set on the agent (`setConfig`).
  func choose(model: String) {
    picks.model = model
    backend?.choose(model: model)
  }

  func choose(effort: String) {
    picks.effort = effort
    backend?.choose(effort: effort)
  }

  func choose(mode: ModeChoice) {
    picks.mode = mode
    backend?.choose(mode: mode)
  }

  /// Adds files to the draft, each path once.
  func attach(_ attachments: [AttachmentState]) {
    for attachment in attachments where !draft.attachments.contains(where: { $0.path == attachment.path }) {
      draft.attachments.append(attachment)
    }
  }

  /// Takes a file out of the draft; a pasted picture's file goes with it, since nothing else names it.
  func detach(_ attachment: AttachmentState) {
    draft.attachments.removeAll { $0.id == attachment.id }
    if attachment.pasted { PastedImages.remove(attachment.path) }
  }
}
