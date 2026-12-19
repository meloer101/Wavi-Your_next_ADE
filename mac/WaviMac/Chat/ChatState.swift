// View state of a GUI session (PRD F23 / F25, Figma 138A, 147): the transcript items and the composer's draft. Plain
// values shaped after src/shared/transcript-chat.ts (`ChatItem`) and src/shared/gui-chat.ts (`GuiState`): a workspace's
// GUI session gets them from its GuiSession (Gui/GuiChatMap.swift) and acts through it; the preview's come from
// PreviewData.
import Foundation
import Observation
import WaviKit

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

  var text: String
  let status: Status
}

/// One file's change (`FileDiff`): its lines as git prints them (` ` / `+` / `-` first), and the counts of the change.
struct FileDiffState: Hashable {
  let path: String
  let lines: [String]
  let added: Int
  let removed: Int
  /// Each line's number in the file (the new file's; a removed line's in the old one), when the hunks give them.
  var numbers: [Int?] = []
}

/// Your message: its words, the files sent with it (pictures drawn as thumbnails, the rest as chips) and when.
struct UserItemState {
  let id: String
  var text: String
  var files: [String] = []
  /// Epoch ms; 0 when not known.
  var at: Double = 0
}

/// A tool call: `name` is the agent's tool name, `arg` the one thing worth showing after the verb; a subagent's call
/// carries what it did (`children`, Figma 147H).
struct ToolItemState {
  let id: String
  let name: String
  var arg: String = ""
  var state: ToolCallState = .ok
  var diff: FileDiffState?
  var todos: [TodoState]?
  var children: [ChatItemState] = []
  /// Epoch ms it started; 0 when not known.
  var at: Double = 0
  /// How long it ran, once done.
  var ms: Double?
  /// Pictures it made or read (a screenshot), drawn as thumbnails.
  var images: [String] = []
  /// A shell call's output (its end, when long), whole command and exit code (Codex reports one, Claude does not):
  /// the console its row opens to (PRD v1.351, Figma 157 ⑥ A).
  var output: String?
  var input: String?
  var exit: Int?
}

/// One transcript item (`ChatItem`, the kinds the GUI session draws).
enum ChatItemState: Identifiable {
  case user(UserItemState)
  /// The agent's words (Markdown); `at` epoch ms.
  case text(id: String, text: AgentText, at: Double = 0)
  case thinking(id: String, text: String, seconds: Int?)
  case tool(ToolItemState)
  case system(id: String, text: String)
  /// The turn's `wavi run` calls as one fan-out graph of the sessions they named (Figma 148F / 148G), at the first call.
  case dispatch(id: String, ids: [String], at: Double)
  /// Wavi's own message (a child's report, a notice of what started): cards or a line, never your bubble (148G / 148H).
  case wavi(id: String, message: WaviMessage, at: Double)

  var id: String {
    switch self {
    case .user(let user): user.id
    case .tool(let tool): tool.id
    case .text(let id, _, _), .thinking(let id, _, _), .system(let id, _), .dispatch(let id, _, _),
      .wavi(let id, _, _):
      id
    }
  }

  /// A turn starts after it: your message, or Wavi's (a report wakes the agent as a message does).
  var startsTurn: Bool {
    switch self {
    case .user, .wavi: true
    default: false
    }
  }

  /// When it came, epoch ms; 0 when not known.
  var at: Double {
    switch self {
    case .user(let user): user.at
    case .tool(let tool): tool.at
    case .text(_, _, let at), .dispatch(_, _, let at), .wavi(_, _, let at): at
    default: 0
    }
  }
}

/// The agent's words, parsed once when the item is made: its Markdown blocks (WaviKit's ChatMarkdown), each block's
/// inline styles (emphasis, `code`, links) parsed too; and the pictures sent with them (an ACP agent's image blocks),
/// drawn under them (Feed.tsx `ImageRow`).
struct AgentText {
  let markdown: String
  let blocks: [RenderedBlock]
  var images: [String] = []

  init(_ markdown: String, images: [String] = []) {
    self.markdown = markdown
    blocks = ChatMarkdown.blocks(markdown).flatMap(RenderedBlock.blocks)
    self.images = images
  }

  init(markdown: String, blocks: [RenderedBlock]) {
    self.markdown = markdown
    self.blocks = blocks
  }

  static func inline(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
  }
}

/// A Markdown block ready to draw: inline Markdown already parsed.
indirect enum RenderedBlock {
  struct Item {
    /// `•`, `◦` or `3.`.
    let marker: String
    let checked: Bool?
    let text: AttributedString
    let depth: Int
  }

  case heading(level: Int, text: AttributedString)
  case paragraph(AttributedString)
  /// `open`: a fence still being written (the streamed reply), drawn plain until it closes.
  case code(language: String?, code: String, open: Bool = false)
  case list(items: [Item])
  case quote([RenderedBlock])
  case table(header: [AttributedString], alignments: [ChatMarkdownAlignment], rows: [[AttributedString]])
  case rule
  /// A GitHub alert or an Insight block, with its blocks (PRD v1.351).
  case callout(ChatCallout, [RenderedBlock])
  /// The `![alt](src)` pictures a paragraph or a list names that may be files, after what is left of its text
  /// (ChatMarkdown.tsx `img`): drawn as thumbnails when they resolve against the session's folder, else as their alt
  /// text. A web or data URL stays in the text, as its alt text; one inside a `code span` is code.
  case pictures([MarkdownPicture])

  struct MarkdownPicture: Hashable {
    let alt: String
    let src: String
  }

  /// A block as drawn: a paragraph or a list that names local pictures becomes its text and then its pictures (an
  /// item left with no text goes).
  static func blocks(_ block: ChatMarkdownBlock) -> [RenderedBlock] {
    switch block {
    case .paragraph(let text):
      let (rest, pictures) = splitPictures(text)
      guard !pictures.isEmpty else { return [RenderedBlock(block)] }
      var out: [RenderedBlock] = []
      if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        out.append(.paragraph(AgentText.inline(rest)))
      }
      return out + [.pictures(pictures)]
    case .list(let ordered, let items):
      var pictures: [MarkdownPicture] = []
      var kept: [ChatMarkdownItem] = []
      for var item in items {
        let (rest, found) = splitPictures(item.text)
        pictures += found
        if found.isEmpty || !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          item.text = rest
          kept.append(item)
        }
      }
      guard !pictures.isEmpty else { return [RenderedBlock(block)] }
      return (kept.isEmpty ? [] : [RenderedBlock(.list(ordered: ordered, items: kept))]) + [.pictures(pictures)]
    default:
      return [RenderedBlock(block)]
    }
  }

  private static let codeSpan = try! NSRegularExpression(pattern: "(`+)[\\s\\S]*?\\1")

  /// A text without its local pictures, and those pictures; a picture inside a code span stays as code.
  private static func splitPictures(_ text: String) -> (rest: String, pictures: [MarkdownPicture]) {
    let code = codeSpan.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
      Range($0.range, in: text)
    }
    let found = GuiFeed.markdownImages(text).filter { image in
      !GuiFeed.isRemoteImage(image.src) && !code.contains { $0.overlaps(image.range) }
    }
    var rest = text
    for image in found.reversed() { rest.removeSubrange(image.range) }
    return (rest, found.map { MarkdownPicture(alt: $0.alt, src: $0.src) })
  }

  /// The files of the pictures in these blocks (quotes included), in order, against the session's folder.
  static func picturePaths(_ blocks: [RenderedBlock], cwd: String?) -> [String] {
    blocks.flatMap { block -> [String] in
      switch block {
      case .pictures(let pictures): pictures.compactMap { GuiFeed.markdownImagePath($0.src, cwd: cwd) }
      case .quote(let inner), .callout(_, let inner): picturePaths(inner, cwd: cwd)
      default: []
      }
    }
  }

  init(_ block: ChatMarkdownBlock) {
    switch block {
    case .heading(let level, let text): self = .heading(level: level, text: AgentText.inline(text))
    case .paragraph(let text): self = .paragraph(AgentText.inline(text))
    case .code(let language, let code): self = .code(language: language, code: code)
    case .list(let ordered, let items):
      self = .list(
        items: items.map { item in
          let marker = ordered && item.depth == 0 ? "\(item.number ?? 1)." : item.depth == 0 ? "•" : "◦"
          return Item(marker: marker, checked: item.checked, text: AgentText.inline(item.text), depth: item.depth)
        })
    case .quote(let blocks): self = .quote(blocks.flatMap(RenderedBlock.blocks))
    case .table(let header, let alignments, let rows):
      self = .table(
        header: header.map(AgentText.inline), alignments: alignments, rows: rows.map { $0.map(AgentText.inline) })
    case .rule: self = .rule
    case .callout(let kind, let blocks): self = .callout(kind, blocks.flatMap(RenderedBlock.blocks))
    }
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
  var image: Bool { GuiAttachments.isImagePath(path) }

  var name: String { (path as NSString).lastPathComponent }
}

/// What the composer holds for one session: kept while you switch sessions (src/renderer/composer/drafts.ts).
struct DraftState {
  var text = ""
  var attachments: [AttachmentState] = []

  var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty }
}

/// The composer's pickers (`GuiPicks`): model, reasoning effort and mode (a permission level or plan), and the two
/// switches under the mode (快速, Ultracode; nil when the agent has none).
struct PicksState: Equatable {
  var model: String
  var effort: String
  var mode: ModeChoice
  var fast: Bool? = nil
  var ultracode: Bool? = nil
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

  /// Figma 65 / 147J: each mode's mark, on the button and in its list.
  var symbol: String {
    switch self {
    case .ask: "hand.raised"
    case .acceptEdits: "pencil"
    case .auto: "checkmark.shield"
    case .fullAccess: "lock"
    case .plan: "folder"
    }
  }
}

/// One option of a picker, as the agent lists it (`GuiConfigOption.values`); its label is the agent's.
struct PickOption: Identifiable, Hashable {
  let value: String
  let label: String

  var id: String { value }
}

/// Figma 147K: an agent the model picker of an empty GUI session offers, with the models known for it (none yet: asked
/// when it is chosen in the picker's strip) and the one it last ran with. One that cannot run as GUI here is dimmed
/// (model.ts `guiAgentMenu`): its adapter is missing, or it is not installed.
struct AgentChoice: Identifiable, Hashable {
  enum Use: Hashable {
    case ready
    /// Installed, but its GUI needs this adapter first (Amp without amp-acp).
    case needsAdapter(String)
    case notInstalled
  }

  let agent: CliAgent
  var models: [PickOption]
  var picked: String?
  /// The session's own agent: its models are the session's.
  var current: Bool
  var use: Use = .ready

  var id: String { agent.rawValue }
}

/// Figma 91 / 147F: the row at the end of a running turn — the call running now (nil: 思考中) and since when.
struct RunRowState: Equatable {
  var verb: String?
  var name: String?
  var arg: String?
  /// Epoch ms the turn started.
  var since: Double
}

/// Figma 98: the message just sent, for its bubble to fly in from the composer.
struct SendLaunch {
  let text: String
  /// Where its first line was in the composer (screen points, y up).
  let from: CGPoint
  let at: Date
  /// The bubble it became, once the agent echoed it.
  var id: String?
}

/// A message just sent, drawn at once until the agent's copy of it is among the items (ChatPane.tsx `pending`): Claude
/// replays it only once it takes it, so without it the run row came before your message.
struct PendingSendState {
  let user: UserItemState
  /// Your messages among the items when it was sent: one more means the agent's copy arrived.
  let users: Int
  /// The turn it started has begun: when that turn ends without the agent's copy (a message the agent keeps no copy
  /// of), it goes.
  var began = false
}

/// Figma 147L: a workflow run waiting for 运行 (its permission prompt).
struct WorkflowAskState: Equatable {
  let id: String
  /// The Workflow call the card stands at.
  let toolId: String
  let name: String
  let phases: [WorkflowPhase]
  /// An answer is on its way: the buttons wait.
  var pending = false
}

/// Figma 90G: what 回退 can take back before a message.
enum RewindChoice: Equatable {
  case both(files: Int)
  case conversation
  case code(files: Int)

  var scope: GuiRewindScope {
    switch self {
    case .both: .both
    case .conversation: .conversation
    case .code: .code
    }
  }
}

/// What a chat reaches: the session's agent (GuiSessions' GuiSession). Every action but the pickers has a default, so a
/// backend that does not offer it (the preview's) needs nothing.
@MainActor
protocol ChatBackend: AnyObject {
  func send(_ text: String, attachments: [String]) async -> GuiSendResult
  /// Interrupts the running turn.
  func stop()
  func choose(model: String)
  func choose(effort: String)
  func choose(mode: ModeChoice)
  /// 快速 / Ultracode on or off (Figma 147J).
  func choose(fast: Bool)
  func choose(ultracode: Bool)
  /// Figma 147C: asks again from the message `id` with `text`; nil when it went, else why not.
  func edit(_ id: String, text: String) async -> String?
  /// Figma 147B: what 回退 to before the message `id` can take back.
  func rewindChoices(_ id: String) async -> [RewindChoice]
  /// Back to before the message `id`; nil when it went, else why not.
  func rewind(_ id: String, scope: GuiRewindScope) async -> String?
  /// The chosen versions changed (`ChatSession.viewing`): the transcript is drawn again.
  func redraw()
  /// Figma 147L: 运行 or 拒绝 on a workflow's ask; false when the answer did not go.
  func answerWorkflow(_ id: String, allow: Bool) -> Bool
  /// Figma 147M: 停止 on a running workflow; false when it did not stop.
  func stopWorkflow(_ taskId: String) async -> Bool
  /// Figma 147K: before anything is said, another agent (`model` among its picks when one was chosen) or the main
  /// worktree of another project.
  func switchAgent(_ agent: CliAgent, model: String?)
  func switchProject(worktreeId: String)
  func models(of agent: CliAgent) async -> [PickOption]
}

extension ChatBackend {
  func switchAgent(_ agent: CliAgent, model: String?) {}
  func switchProject(worktreeId: String) {}
  func models(of agent: CliAgent) async -> [PickOption] { [] }
  func choose(fast: Bool) {}
  func choose(ultracode: Bool) {}
  func edit(_ id: String, text: String) async -> String? { nil }
  func rewindChoices(_ id: String) async -> [RewindChoice] { [] }
  func rewind(_ id: String, scope: GuiRewindScope) async -> String? { nil }
  func redraw() {}
  func answerWorkflow(_ id: String, allow: Bool) -> Bool { false }
  func stopWorkflow(_ taskId: String) async -> Bool { true }
}

/// One GUI session's chat. Observed property by property, so typing (the draft) redraws the composer only, not the
/// transcript.
@MainActor
@Observable
final class ChatSession {
  /// The session this chat is (set by ChatStore): the dispatcher its dispatch views speak for.
  @ObservationIgnored var owner = ""
  /// What the chat says of its dispatch (DispatchGui): reports that reached it, requests that never opened, when you
  /// last wrote, and the sessions its graphs draw.
  var dispatchFacts = DispatchChatFacts()
  var items: [ChatItemState] {
    didSet {
      blockCache = nil
      if let pendingSend, Self.sentUsers(items) > pendingSend.users { self.pendingSend = nil }
      bindLaunch(after: oldValue)
      if hasItems == items.isEmpty { hasItems = !items.isEmpty }
    }
  }
  /// The chat has items: what `isEmpty` reads, so a view that only asks whether the chat is empty (the welcome line,
  /// the composer's agent switch) does not run again for every item that comes.
  private(set) var hasItems = false
  /// The message just sent, until the agent's copy of it arrives.
  private(set) var pendingSend: PendingSendState? {
    didSet { blockCache = nil }
  }
  /// A turn is running: the composer shows stop instead of send.
  var busy: Bool {
    didSet {
      guard busy != oldValue else { return }
      blockCache = nil
      if busy { pendingSend?.began = true } else if pendingSend?.began == true { pendingSend = nil }
    }
  }
  /// The transcript's blocks and turn ends, worked out once per change of the items or of `busy`, not on every draw.
  @ObservationIgnored private var blockCache: TranscriptLayout?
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
  /// The agent's `/` commands and skills (Figma 147D).
  var commands: [GuiCommand] = []
  /// Figma 147A: the ‹ 2 / 2 › switch under each edited message, by message id (the earlier version's own id while
  /// one is shown).
  var versions: [String: BranchSwitch] = [:]
  /// Items of an earlier version being shown: they cannot be edited or rewound.
  var readOnly: Set<String> = []
  /// The version chosen per edited message (absent = the current one); back to the current ones when a message is
  /// added.
  @ObservationIgnored private(set) var viewing: [String: Int] = [:]
  @ObservationIgnored private var viewingUsers = 0
  /// The agent can ask again from an earlier message (Claude, `GuiChat.guiCanEdit`).
  var canEdit = false
  /// Figma 147C: the message being edited in place.
  var editing: String?
  /// Figma 147F: long messages of yours opened past their fold, by id.
  var expanded: Set<String> = []
  /// Figma 147F: the row at the end of a running turn.
  var run: RunRowState?
  /// Figma 153: the groups of steps you opened, by the id of an item in each (`opens`); one opened in the run row stays
  /// open once it folds.
  var openSteps: Set<String> = []
  /// Figma 153D: the thoughts you opened to all they say, by id.
  var openThoughts: Set<String> = []
  /// Figma 147M: Claude's workflow runs, by their Workflow call's id.
  var workflows: [String: WorkflowRun] = [:]
  /// Figma 147L: the workflow run waiting for 运行.
  var workflowAsk: WorkflowAskState?
  /// Why an edit, a rewind or a send did not go; shown at the end of the transcript.
  var notice: String?
  /// Messages sent from the composer: the chat goes to its foot on each one, scrolled up or not (SessionDetail).
  private(set) var sends = 0
  /// Figma 147G: the files a permission prompt asks to change, by the prompt's id.
  var permissionFiles: [String: [FileDiffState]] = [:]
  /// Figma 147K: the project the session works in, named in the welcome line.
  var project: String?
  /// Figma 147K: before anything is said, the agents the model menu lists first and the projects the welcome line
  /// moves the session between, with the session's own (empty: no switching, as in the preview).
  var agentChoices: [AgentChoice] = []
  var projectChoices: [GuiRetarget.ProjectChoice] = []
  var projectId: String?
  /// Figma 147K: the session is moving to another agent or project; until the new agent is attached nothing is sent
  /// (the draft stays in the composer).
  var switching = false
  /// The session's folder: a relative Markdown picture is read against it (ChatMarkdown.tsx `worktreeOf`).
  var cwd: String?
  /// Figma 98: the message just sent, for its bubble to fly in from the composer.
  @ObservationIgnored var launch: SendLaunch?
  /// The session's agent (Gui/GuiSessions): sends, stops and picks go to it; without one (the preview) they only
  /// change this view state.
  @ObservationIgnored weak var backend: (any ChatBackend)?

  init(
    items: [ChatItemState], busy: Bool, picks: PicksState, models: [PickOption], efforts: [String], contextUsed: Double
  ) {
    self.items = items
    hasItems = !items.isEmpty
    self.busy = busy
    self.picks = picks
    self.models = models
    self.efforts = efforts
    self.contextUsed = contextUsed
  }

  /// The transcript's blocks (model.ts `buildFeed`), the finished turns' ends and the task list shown on its own;
  /// reading it observes `items`, `pendingSend` and `busy`.
  var layout: TranscriptLayout {
    let items = items
    let pending = pendingSend
    let busy = busy
    if let blockCache { return blockCache }
    let blocks = TranscriptBlock.blocks(of: Self.withPending(items, pending))
    let layout = TranscriptLayout(
      blocks: blocks, ends: TranscriptBlock.turnEnds(blocks, ongoing: busy),
      tasks: TranscriptBlock.taskList(in: items, busy: busy))
    blockCache = layout
    return layout
  }

  /// Figma 147K: nothing said, running or waiting yet.
  var isEmpty: Bool { !hasItems && !busy && pendingSend == nil }

  /// Figma 147K: the model menu lists the agents first (nothing said yet, and an agent to switch to).
  var switchesAgent: Bool { isEmpty && backend != nil && agentChoices.contains { !$0.current && $0.use == .ready } }

  /// Sends the draft and empties the composer; nothing when there is nothing to send. To the agent when there is one:
  /// drawn at once until its echo replaces it, unless a turn runs or messages wait, when it joins the queue (ChatPane
  /// `willQueue`); a failed send goes back into the composer. The preview appends it at once.
  func send(from: CGPoint? = nil) {
    guard !draft.isEmpty, !switching else { return }
    let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let files = draft.attachments.map(\.path)
    if let from { launch = SendLaunch(text: text, from: from, at: Date()) }
    notice = nil
    if let backend {
      let willQueue = busy || pendingSend != nil || items.contains { $0.id.hasPrefix("gui-queued-") }
      var pendingId: String?
      if !willQueue {
        let user = UserItemState(id: "gui-pending-\(UUID().uuidString)", text: text, files: files, at: Self.now())
        pendingSend = PendingSendState(user: user, users: Self.sentUsers(items))
        launch?.id = user.id
        pendingId = user.id
      }
      let sent = draft
      Task {
        let result = await backend.send(text, attachments: files)
        settle(result, pendingId: pendingId, draft: sent)
      }
    } else {
      items.append(.user(UserItemState(id: UUID().uuidString, text: text, files: files, at: Self.now())))
    }
    draft = DraftState()
    sends += 1
  }

  /// What became of a send: queued behind a turn, it is drawn in the queue instead; failed, the reason shows under the
  /// transcript and a message that was drawn at once goes back into an empty composer (`draft`, the composer as it
  /// was), even when the failed turn's end already took the drawn one away.
  private func settle(_ result: GuiSendResult, pendingId: String?, draft sent: DraftState) {
    guard let pendingId else {
      if case .failed(let reason) = result { notice = reason }
      return
    }
    if pendingSend?.user.id == pendingId, result != .ok(queued: false) { pendingSend = nil }
    guard case .failed(let reason) = result else { return }
    notice = reason
    if draft.isEmpty { draft = sent }
  }

  /// Your messages the agent has (not the ones waiting in the queue).
  static func sentUsers(_ items: [ChatItemState]) -> Int {
    items.reduce(0) { if case .user(let user) = $1, !user.id.hasPrefix("gui-queued-") { $0 + 1 } else { $0 } }
  }

  /// The items with the message just sent after the transcript proper: before the streamed reply and the queue.
  static func withPending(_ items: [ChatItemState], _ pending: PendingSendState?) -> [ChatItemState] {
    guard let pending else { return items }
    var at = items.endIndex
    while at > items.startIndex, items[at - 1].id == "gui-live" || items[at - 1].id.hasPrefix("gui-queued-") { at -= 1 }
    var out = items
    out.insert(.user(pending.user), at: at)
    return out
  }

  /// The message just sent arrived: the motion belongs to that bubble only (not a queued one, not an earlier message
  /// with the same words).
  private func bindLaunch(after old: [ChatItemState]) {
    guard let launch, launch.id == nil else { return }
    let before = Set(old.map(\.id))
    for case .user(let user) in items
    where !before.contains(user.id) && !user.id.hasPrefix("gui-queued-") && user.text == launch.text {
      self.launch?.id = user.id
      return
    }
  }

  /// Figma 147K: before anything is said, the session runs another agent (with `model` when one was picked) or moves to
  /// another project's main worktree; its agent starts again there. Nothing once anything was said.
  func switchAgent(_ agent: CliAgent, model: String?) {
    guard isEmpty else { return }
    backend?.switchAgent(agent, model: model)
  }

  func switchProject(_ choice: GuiRetarget.ProjectChoice) {
    guard isEmpty, choice.projectId != projectId else { return }
    backend?.switchProject(worktreeId: choice.worktreeId)
  }

  /// The models of an agent no session has listed yet, asked of the agent (empty when it lists none).
  func models(of agent: CliAgent) async -> [PickOption] { await backend?.models(of: agent) ?? [] }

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

  func choose(fast: Bool) {
    picks.fast = fast
    backend?.choose(fast: fast)
  }

  func choose(ultracode: Bool) {
    picks.ultracode = ultracode
    backend?.choose(ultracode: ultracode)
  }

  /// Figma 147L: 运行 or 拒绝 on the workflow's ask; the buttons wait for the answer to land.
  func answerWorkflow(allow: Bool) {
    guard let ask = workflowAsk, !ask.pending else { return }
    guard let backend else {
      workflowAsk = nil
      return
    }
    workflowAsk?.pending = true
    // Not taken: the buttons work again, and why shows under the transcript.
    if !backend.answerWorkflow(ask.id, allow: allow) {
      if workflowAsk?.id == ask.id { workflowAsk?.pending = false }
      notice = String(ui: "没能回答 \(ask.name)，再试一次")
    }
  }

  /// Figma 147M: 停止 on a running workflow; why not when it did not stop.
  func stopWorkflow(_ run: WorkflowRun) {
    guard let taskId = run.taskId, let backend else { return }
    Task {
      if await !backend.stopWorkflow(taskId) { notice = String(ui: "没能停下 \(run.name)") }
    }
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

  // MARK: - Versions, edit, rewind (Figma 147A–C)

  /// The number of your messages, for a chosen version to last only until the next one is added.
  var userCount: Int { items.reduce(0) { if case .user = $1 { $0 + 1 } else { $0 } } }

  /// The chosen versions, as long as no message was added since they were chosen.
  func currentViewing(users: Int) -> [String: Int] {
    if users != viewingUsers { viewing = [:] }
    return viewing
  }

  /// ‹ / ›: shows version `index` of the message `messageId`.
  func view(_ messageId: String, _ index: Int, users: Int) {
    if users != viewingUsers { viewing = [:] }
    viewingUsers = users
    viewing[messageId] = index
    backend?.redraw()
  }

  /// 编辑 sent: the agent asks again from the message; the box closes once it went.
  func saveEdit(_ id: String, text: String) async -> String? {
    notice = nil
    guard let backend else {
      // The preview: the message changes and what came after it goes.
      if let at = items.firstIndex(where: { $0.id == id }), case .user(var user) = items[at] {
        user.text = text
        items = Array(items[..<at]) + [.user(user)]
      }
      editing = nil
      return nil
    }
    let reason = await backend.edit(id, text: text)
    if let reason { notice = reason } else { editing = nil }
    return reason
  }

  /// 回退 chosen: back to before the message; it goes back into the composer (as Claude Code does), unless only the
  /// code went back.
  func rewind(_ id: String, scope: GuiRewindScope) async {
    notice = nil
    guard let at = items.firstIndex(where: { $0.id == id }), case .user(let user) = items[at] else { return }
    if let backend {
      if let reason = await backend.rewind(id, scope: scope) {
        notice = reason
        return
      }
    } else if scope != .code {
      items = Array(items[..<at])
    }
    guard scope != .code else { return }
    if !user.text.isEmpty { draft.text = draft.text.isEmpty ? user.text : "\(draft.text) \(user.text)" }
    attach(user.files.map { AttachmentState(path: $0) })
  }

  static func now() -> Double { Date().timeIntervalSince1970 * 1000 }
}

/// What a GUI dispatcher's chat says of its dispatch (gui/model.ts `reportedChildren`, `dispatchOutcomes`, `lastUserAt`).
struct DispatchChatFacts: Equatable {
  var reported: Set<String> = []
  var outcomes: [String: Outcome] = [:]
  var lastUserAt: Double?
  /// The sessions the chat's graphs draw: a request among them is answered there, not on a bar.
  var drawn: Set<String> = []

  struct Outcome: Equatable {
    var declined: DispatchNode.Declined
    var title: String
  }

  var outcomeTuples: [String: (outcome: DispatchNode.Declined, title: String)] {
    outcomes.mapValues { ($0.declined, $0.title) }
  }
}
