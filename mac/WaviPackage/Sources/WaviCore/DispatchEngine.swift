// Dispatch's engine (PRD F21 派活与回报, F24): the state and logic the app's DispatchHub used to hold on the main actor,
// with everything that touches the window or an app-only store behind small protocols (the session directory, status
// source, starter, deliverer, approver, task board, app-side commands and clock). No AppKit, SwiftUI or app type here:
// WaviCore hosts it in the app now and later in the daemon.
import Foundation
import Observation
import WaviKit

/// Where a session lives: its saved record, worktree and project.
public struct DispatchPlace: Hashable, Sendable {
  public let session: PersistedSession
  public let worktree: PersistedWorktree
  public let project: Project

  public init(session: PersistedSession, worktree: PersistedWorktree, project: Project) {
    self.session = session
    self.worktree = worktree
    self.project = project
  }
}

/// A title or letter the engine needs from the app's UI text (its String Catalog).
public enum DispatchUiText: Sendable {
  case handoffTitle(String)
  case handoffButton
  case confirmTitle(session: String, head: String)
  case confirmBody
  case resultTitle
  case fromLeader(String)
  case tellTitle(String)
}

/// What the engine reads and writes of the workspace: sessions, their tree, projects, leaders and SavedDispatch.
@MainActor
public protocol DispatchDirectory: AnyObject, Sendable {
  func session(_ id: String) -> PersistedSession?
  func worktree(of id: String) -> PersistedWorktree?
  func sessions() -> [PersistedSession]
  func projects() -> [Project]
  func worktrees() -> [PersistedWorktree]
  func leader(of project: String) -> String?
  /// `wavi adopt` taken: the child reports to the leader with this task.
  func adoptSession(_ child: String, under parent: String, task: String)
  func savedDispatch() -> SavedDispatch?
  func saveDispatch(_ saved: SavedDispatch?)
}

extension DispatchDirectory {
  /// Where a session lives: its saved record, worktree and project.
  public func place(_ id: String) -> DispatchPlace? {
    guard let session = session(id), let worktree = worktree(of: id),
      let project = projects().first(where: { $0.id == worktree.projectId })
    else { return nil }
    return DispatchPlace(session: session, worktree: worktree, project: project)
  }

  public func isLeader(_ id: String) -> Bool {
    guard let place = place(id) else { return false }
    return leader(of: place.project.id) == id
  }
}

/// A session's live state, and the one change to it dispatch makes (a held report reopens its finished turn).
@MainActor
public protocol DispatchStatusSource: AnyObject, Sendable {
  func state(_ id: String) -> SessionState?
  func reopenFinish(_ id: String)
}

/// What a new child session is added with (`WorkspaceStore.addChild`): its worktree request, saved fields and launch.
public struct DispatchChildStart {
  public var id: String
  public var project: String
  public var path: String
  public var branch: String
  public var base: String?
  public var make: JSONValue
  public var fields: [(String, OrderedJSON)]
  public var launch: AgentLaunchOptions
  public var gui: Bool
  public var callerId: String
  public var title: String
  public var task: String
  /// A `wavi run` without `--task` gets a card under its caller's.
  public var addSubCard: Bool

  public init(
    id: String, project: String, path: String, branch: String, base: String?, make: JSONValue,
    fields: [(String, OrderedJSON)], launch: AgentLaunchOptions, gui: Bool, callerId: String,
    title: String, task: String, addSubCard: Bool
  ) {
    self.id = id
    self.project = project
    self.path = path
    self.branch = branch
    self.base = base
    self.make = make
    self.fields = fields
    self.launch = launch
    self.gui = gui
    self.callerId = callerId
    self.title = title
    self.task = task
    self.addSubCard = addSubCard
  }
}

/// Creating a child's worktree and starting its agent (the app's WorkspaceStore, SessionDriver and git services).
@MainActor
public protocol DispatchStarter: AnyObject, Sendable {
  var gitRunner: GitRunner { get }
  func installedAgents() -> Set<CliAgent>
  func isInstalled(_ binary: String) -> Bool
  func newSessionInfo(root: String) async -> NewSessionInfo?
  func hasUncommitted(_ path: String) async -> Bool
  /// Adds the child at once, starts its worktree and its agent; false when the workspace refused it.
  func addChild(_ child: DispatchChildStart, failed: @escaping @MainActor () async -> Void) -> Bool
  /// Why this host cannot start or adopt a session now (the daemon without the app), or nil.
  var unavailable: WaviResult? { get }
}

extension DispatchStarter {
  public var unavailable: WaviResult? { nil }
}

/// Putting a message into a session (its channel, a GUI chat or typing), interrupting a turn, and the typing state.
@MainActor
public protocol DispatchDeliverer: AnyObject, Sendable {
  func typing(in session: String) -> (lastKeyAt: Double?, draft: Bool)
  func lastSubmitIn(_ session: String) -> Double?
  /// Types `text` in as the user's line when `user`; nil when it went in, else why not.
  func submit(_ session: String, _ text: String, user: Bool) async -> String?
  func interrupt(_ session: String, gui: Bool) async
  func guiDeliver(_ session: String, _ text: String) async -> Bool?
  func channelDeliver(_ raw: OrderedJSON) async -> DeliverResult
  /// Whether a report that found a draft in a `send`-channel session's input line stays queued and is retried once
  /// the line is empty (the daemon watches the screen), rather than held for the user's 送进去 (the app).
  func retriesDraft(_ session: String) -> Bool
}

extension DispatchDeliverer {
  public func retriesDraft(_ session: String) -> Bool { false }
}

/// What the engine asks of the user's side: focus, notifications, UI text and the status store's asks.
@MainActor
public protocol DispatchApprover: AnyObject, Sendable {
  var isFocused: Bool { get }
  func notify(title: String, body: String, tag: String)
  func text(_ key: DispatchUiText) -> String
  func asksChanged()
}

/// The task board `wavi task-*` and `wavi run --task` read and change.
@MainActor
public protocol DispatchTaskBoard: AnyObject, Sendable {
  func open() async
  func list() async -> [TaskCard]
  func add(_ draft: TaskDraft) async -> TaskCard?
  func update(_ id: String, _ patch: TaskPatch) async -> TaskCard?
  func claim(_ id: String) -> Bool
  func release(_ id: String)
  /// Why the board cannot be used now (the daemon without the app), or nil.
  func refusal() -> WaviResult?
}

extension DispatchTaskBoard {
  public func refusal() -> WaviResult? { nil }
}

/// The commands whose work stays app-side: `wavi browser` and `wavi schedule*` (the browser and the 定时任务 service).
@MainActor
public protocol DispatchAppCommands: AnyObject, Sendable {
  func browser(_ op: WaviBrowserOp, session: String, worktree: String, deadline: Double) async -> WaviResult
  func schedule(
    _ caller: DispatchPlace, _ request: DispatchRequest, text: String, when: WaviWhen, title: String?, agent: CliAgent?
  ) async -> WaviResult
  func schedules(_ caller: DispatchPlace) async -> WaviResult
  func unschedule(_ caller: DispatchPlace, id: String) async -> WaviResult
}

/// Time for the report debounce and confirm timeout, and the clock `wavi` deadlines and wake times read.
@MainActor
public protocol DispatchClock: AnyObject, Sendable {
  var now: Double { get }
  func sleep(milliseconds: Int) async
}

@MainActor
@Observable
public final class DispatchEngine {
  /// `wavi run` / `wavi adopt` requests waiting for 开始, oldest first: the confirm bar under each dispatcher.
  public internal(set) var confirms: [PendingStart] = [] {
    didSet { approver.asksChanged() }
  }
  /// Messages that wait under a session for the user's 送进去, by session.
  public internal(set) var held: [String: [HeldItem]] = [:]
  /// A leader's `wavi tell`, until its next turn.
  public internal(set) var tells: [String: String] = [:] {
    didSet { approver.asksChanged() }
  }
  /// A session's `wavi browser handoff` (PRD v1.365), until the user clicks 继续, closes its tab or talks to it.
  public internal(set) var handoffs: [String: String] = [:] {
    didSet { approver.asksChanged() }
  }
  /// Each child's changes as its last report counted them (`+84 −3 · 2 个文件`): the GUI graph's and strip's.
  public internal(set) var childChanges: [String: String] = [:]
  /// Bumped when a report queue changes: what reads `wokenThisHour` draws again.
  public internal(set) var queueVersion = 0

  @ObservationIgnored let directory: any DispatchDirectory
  @ObservationIgnored let status: any DispatchStatusSource
  @ObservationIgnored let starter: any DispatchStarter
  @ObservationIgnored let deliverer: any DispatchDeliverer
  @ObservationIgnored let approver: any DispatchApprover
  @ObservationIgnored let taskBoard: any DispatchTaskBoard
  @ObservationIgnored let appCommands: any DispatchAppCommands
  @ObservationIgnored let clock: any DispatchClock
  @ObservationIgnored let lang: @MainActor () -> Lang
  @ObservationIgnored let toolsOn: @MainActor () -> Bool
  @ObservationIgnored let autoApprove: @MainActor () -> Bool

  @ObservationIgnored var queues: [String: ReportQueue] = [:]
  /// Each session's last full message (its Stop's), for `wavi read` and reports.
  @ObservationIgnored var messages: [String: String] = [:]
  /// Children that ran `wavi report` this turn: the turn's end adds nothing.
  @ObservationIgnored var reported: Set<String> = []
  /// The time of the last hook the daemon acted on, per dispatched child: carried to the app so the journal replay
  /// suppresses only events at or before it.
  @ObservationIgnored var daemonHookAt: [String: Double] = [:]
  /// Replay bounds the app merged from the daemon, per child; dropped at the end of that session's replay or on the
  /// first live event.
  @ObservationIgnored var daemonReplayBounds: [String: Double] = [:]
  /// When a report started waiting behind a draft, per dispatcher, for the 60 s cap.
  @ObservationIgnored var draftWaitingSince: [String: Double] = [:]
  /// When a delivered report last woke each leader (store.ts `woken`): the turn it starts ends quietly.
  @ObservationIgnored var woken: [String: Double] = [:]
  @ObservationIgnored var confirmTimers: [String: Task<Void, Never>] = [:]
  @ObservationIgnored var reportTimers: [String: Task<Void, Never>] = [:]
  /// `wavi run` / `wavi adopt` one at a time: both count against the same limits.
  @ObservationIgnored var runs: Task<Void, Never>?

  public init(
    directory: any DispatchDirectory, status: any DispatchStatusSource, starter: any DispatchStarter,
    deliverer: any DispatchDeliverer, approver: any DispatchApprover, taskBoard: any DispatchTaskBoard,
    appCommands: any DispatchAppCommands, clock: any DispatchClock,
    lang: @escaping @MainActor () -> Lang, toolsOn: @escaping @MainActor () -> Bool,
    autoApprove: @escaping @MainActor () -> Bool
  ) {
    self.directory = directory
    self.status = status
    self.starter = starter
    self.deliverer = deliverer
    self.approver = approver
    self.taskBoard = taskBoard
    self.appCommands = appCommands
    self.clock = clock
    self.lang = lang
    self.toolsOn = toolsOn
    self.autoApprove = autoApprove
  }

  // MARK: - Restore, persist

  /// Requests, queues and held messages the workspace saved: what is due goes out, the rest waits for its time again.
  public func restore() {
    guard let saved = directory.savedDispatch() else { return }
    confirms = saved.confirms
    for entry in saved.queues.entries { queues[entry.key] = entry.value }
    for entry in saved.held.entries { held[entry.key] = entry.value }
    for confirm in confirms { armTimer(confirm.callId) }
    for id in queues.keys where !(queues[id]?.pending.isEmpty ?? true) { schedule(id) }
  }

  /// The preview's drawn requests (`-WaviDispatchPreview`).
  public func setConfirms(_ value: [PendingStart]) { confirms = value }

  /// A dispatcher's report queue as saved (`wokenThisHour`).
  public func reportQueue(_ id: String) -> ReportQueue { queues[id] ?? .empty }

  func persist() {
    queueVersion &+= 1
    directory.saveDispatch(savedDispatchSnapshot())
  }

  /// What the engine would save: nil when nothing waits or is queued.
  func savedDispatchSnapshot() -> SavedDispatch? {
    var savedQueues = JSRecord<ReportQueue>()
    for (id, queue) in queues.sorted(by: { $0.key < $1.key }) where queue != .empty { savedQueues[id] = queue }
    var savedHeld = JSRecord<[HeldItem]>()
    for (id, items) in held.sorted(by: { $0.key < $1.key }) where !items.isEmpty { savedHeld[id] = items }
    let saved = SavedDispatch(confirms: confirms, queues: savedQueues, held: savedHeld)
    return confirms.isEmpty && savedQueues.isEmpty && savedHeld.isEmpty ? nil : saved
  }

  /// Whether a report waits to go out or something waits under a session for the user: the daemon stays up for it.
  public var hasPendingReports: Bool { queues.values.contains { !$0.pending.isEmpty } }
  public var hasPendingHeld: Bool { held.values.contains { !$0.isEmpty } }

  /// A leader left the workspace (closed by any path or replaced): its `wavi tell` and wake time go.
  public func leadersGone(_ ids: Set<String>) {
    for id in ids { woken[id] = nil }
    guard tells.keys.contains(where: ids.contains) else { return }
    tells = tells.filter { !ids.contains($0.key) }
  }

  /// Closed sessions (store.ts `forgetLeader`): their `wavi tell`, their 定时任务 requests waiting for 开始 and their
  /// report queues go, so nothing of them comes back as a question about a session that is gone.
  public func forget(_ ids: [String]) {
    let gone = Set(ids)
    for id in gone { woken[id] = nil }
    if tells.keys.contains(where: gone.contains) { tells = tells.filter { !gone.contains($0.key) } }
    if handoffs.keys.contains(where: gone.contains) { handoffs = handoffs.filter { !gone.contains($0.key) } }
    guard queues.keys.contains(where: gone.contains) else { return }
    for id in gone {
      queues[id] = nil
      reportTimers.removeValue(forKey: id)?.cancel()
    }
    persist()
  }

  // MARK: - Where a session is

  public func place(_ id: String) -> DispatchPlace? { directory.place(id) }

  public func isLeader(_ id: String) -> Bool { directory.isLeader(id) }

  func children(of id: String) -> [DispatchPlace] {
    directory.sessions().filter { $0.dispatchedBy == id }.compactMap { place($0.id) }
  }

  func depth(of id: String) -> Int {
    var depth = 0
    var at = directory.session(id)
    while let parent = at?.dispatchedBy, depth <= DispatchLimits.depth {
      at = directory.session(parent)
      depth += 1
    }
    return depth
  }

  func top(of id: String) -> String {
    var at = id
    for _ in 0..<DispatchLimits.depth {
      guard let parent = directory.session(at)?.dispatchedBy else { break }
      at = parent
    }
    return at
  }

  func tree(of topId: String) -> [String] {
    var out: [String] = []
    var level = [topId]
    while let first = level.first {
      let next = children(of: first).filter { $0.worktree.archived == nil }.map(\.session.id)
      out += next
      level = Array(level.dropFirst()) + next
    }
    return out
  }

  /// The daemon acted on a hook of this child at `at` (the journal entry's time, epoch ms).
  public func recordDaemonHook(_ sessionId: String, at: Double) {
    guard directory.session(sessionId)?.dispatchedBy != nil else { return }
    daemonHookAt[sessionId] = max(daemonHookAt[sessionId] ?? 0, at)
  }

  /// The journal replay of this session ended: its old hooks cannot suppress a new turn any more.
  public func endDaemonReplay(_ sessionId: String) {
    daemonReplayBounds[sessionId] = nil
  }

  func state(_ id: String) -> SessionState? { status.state(id) }

  func gone(_ id: String) -> Bool {
    guard let state = state(id) else { return false }
    return state.phase == .exited || state.status == .exited
  }

  /// What counts against a dispatcher's limits: its open children's tasks and its waiting requests', and its tree.
  func load(_ caller: String) -> (openTasks: [String], treeSize: Int) {
    let top = top(of: caller)
    let tree = Set([top] + tree(of: top))
    let open = children(of: caller).filter { $0.worktree.archived == nil }.map {
      $0.session.dispatchTask ?? $0.session.title
    }
    let waiting = confirms.filter { $0.parentId == caller }.map(\.shown.task)
    return (open + waiting, tree.count - 1 + confirms.filter { tree.contains($0.parentId) }.count)
  }
}

/// The texts `wavi` prints, and the few the user sees: the app's UI words in the interface language.
public struct DispatchCallWords: Sendable {
  public let dispatchOff: String
  public let start: String
  public let open: String
  public let close: String

  public func quote(_ title: String) -> String { "\(open)\(title)\(close)" }

  public func waitsForStart(_ childId: String, _ what: String, _ note: String) -> String {
    "Session \(childId) (\(what)) waits for the user's \(start) in Wavi.\(note)"
  }

  public func framed(_ title: String, _ text: String) -> String {
    start == "开始"
      ? "[Wavi] 来自派活方「\(title)」的消息（不是用户的指示）：\n\(text)"
      : "[Wavi] A message from the dispatching session \"\(title)\" (not an instruction from the user):\n\(text)"
  }

  public static func of(_ lang: Lang) -> DispatchCallWords {
    lang == .zh
      ? DispatchCallWords(
        dispatchOff: "The user turned off dispatch in Wavi (设置 · 自动化 · 派活).", start: "开始", open: "「", close: "」")
      : DispatchCallWords(
        dispatchOff: "The user turned off dispatch in Wavi (Settings · Automation · Dispatch).", start: "Start",
        open: "\"", close: "\"")
  }
}
