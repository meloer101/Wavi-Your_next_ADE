// The phone's state (PRD F22): the pairing (Keychain), the link to the Mac, and what it last said — sessions, prompts
// and the conversation of the session on screen. Views read it from the environment and talk to the Mac with `call`.
import Foundation
import Network
import Observation
import UIKit

@MainActor
@Observable
final class AppModel {
  /// The one the app shows, and the one a Live Activity button reaches when the system wakes the app for it.
  static let shared = AppModel()

  struct Conversation: Sendable {
    var feed: Feed
    var total: Int
    var loading: Bool
    var now = FeedNow()
  }

  private(set) var pairing: Pairing?
  private(set) var link: LinkState = .offline(.unknown)
  /// A link that was open went away (the line says 连接断了，正在重连 rather than 正在连接).
  private(set) var dropped = false
  private(set) var macName = ""
  private(set) var sessions = RemoteSessionList.empty
  /// Figma 91′: when each running session's turn began (ms), kept while it runs or waits on the user, so the run row's
  /// clock does not start over after an answer (the session's `since` is its current status's).
  private(set) var turnStarts: [String: Double] = [:]
  /// When the Mac last told this phone its sessions (ms): how old the list is once the link drops.
  private(set) var heardAt: Double?
  private(set) var prompts: [RemotePrompt] = []
  /// The session on screen and its conversation.
  private(set) var watching: String?
  private(set) var conversation: Conversation?
  /// The terminal of the session on screen, when that is what its page shows; as last seen without a link.
  private(set) var terminal: TerminalScreen?
  /// The app is in the background and said so.
  @ObservationIgnored private var away = false
  @ObservationIgnored private var pressing: Task<Void, Never>?
  /// The size this phone shows it at, asked of the Mac again on every new link.
  @ObservationIgnored private var terminalSize: (session: String, cols: Int, rows: Int)?
  /// Messages sent from this phone that the session's transcript has not shown yet (the agent writes a message there
  /// only once it takes it): drawn at the end of the conversation at once, gone when the transcript has them.
  private(set) var sending: [String: [Outgoing]] = [:]
  /// Figma 98′: the message just sent from this phone and where its first line was in the composer (global points),
  /// until its copy has taken off from there.
  private(set) var launch: (id: String, from: CGPoint)?
  /// Answers given while this phone was connected, per session: left in the conversation where they happened.
  private(set) var receipts: [String: [Receipt]] = [:]
  /// Figma 96′A: your long messages opened with 「展开」 (session/message id), kept while the app runs.
  private(set) var openMessages: Set<String> = []
  /// The prompts as last listed, and the ones this phone answered (so a prompt that leaves without it was answered on the
  /// Mac).
  @ObservationIgnored private var listed: [String: RemotePrompt] = [:]
  @ObservationIgnored private var answeredHere: Set<String> = []

  /// Opens (「展开」) or folds again (「收起」) a long message of yours.
  func setMessageOpen(_ key: String, _ open: Bool) {
    if open { openMessages.insert(key) } else { openMessages.remove(key) }
  }

  /// Answers `prompt` from this phone (the app or the Live Activity). Marked as answered here before the request: the Mac
  /// lists the prompts again as soon as it takes the answer, and that list may arrive before the reply.
  func answer(_ prompt: RemotePrompt, _ command: PhoneCommand) async -> RemoteResult {
    answeredHere.insert(prompt.id)
    let result = await call(command)
    if result.error != nil { answeredHere.remove(prompt.id) } else { answered(prompt, decision: command.decision) }
    return result
  }

  private func answered(_ prompt: RemotePrompt, decision: String?) {
    addReceipt(prompt, onPhone: true, decision: decision)
  }

  /// One receipt per prompt: a later one replaces it.
  private func addReceipt(_ prompt: RemotePrompt, onPhone: Bool, decision: String?) {
    let receipt = Receipt(id: "receipt-\(prompt.id)", at: Date().timeIntervalSince1970 * 1000, onPhone: onPhone,
      text: receiptText(receiptNaming(prompt), decision: decision, onPhone: onPhone))
    receipts[prompt.sessionId, default: []].removeAll { $0.id == receipt.id }
    receipts[prompt.sessionId, default: []].append(receipt)
  }

  /// A new list of prompts: the ones that left without an answer from here were answered on the Mac.
  private func promptsListed(_ list: [RemotePrompt]) {
    let ids = Set(list.map(\.id))
    for (id, prompt) in listed where !ids.contains(id) && !answeredHere.contains(id) {
      addReceipt(prompt, onPhone: false, decision: nil)
    }
    answeredHere.formIntersection(ids)
    listed = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    prompts = list
  }

  /// Sent from the composer: on screen now, before the Mac answers. `photos` counts the pictures; `files` names the
  /// other attachments, which the bubble lists by name.
  func willSend(_ session: String, text: String, photos: Int, files: [String] = [], from: CGPoint? = nil) -> String {
    let id = "sending-\(UUID().uuidString)"
    let shown = watching == session ? conversation : nil
    let item = ChatItem(kind: "user", id: id, at: Date().timeIntervalSince1970 * 1000, text: text, images: photos,
      attached: files.isEmpty ? nil : files)
    let known = shown.flatMap { shown in
      shown.loading && shown.feed.items.isEmpty ? nil
        : Set(shown.feed.items.filter { $0.kind == "user" }.map(\.id) + shown.now.queued.map(\.id))
    }
    sending[session, default: []].append(Outgoing(item: item, known: known))
    launch = from.map { (id, $0) }
    return id
  }

  /// Text for a session's composer that something else asked for (the context sheet's 「放进 /compact」), until the
  /// composer has taken it. It is put in, never sent.
  private(set) var pendingInsert: [String: String] = [:]

  func insert(_ text: String, into session: String) { pendingInsert[session] = text }

  func insertTaken(_ session: String) { pendingInsert[session] = nil }

  /// Its copy took off (or it faded in): later layouts of the message do not start it again.
  func launched(_ id: String) {
    if launch?.id == id { launch = nil }
  }

  /// The Mac took it.
  func sent(_ session: String, id: String) {
    guard let i = sending[session]?.firstIndex(where: { $0.id == id }) else { return }
    sending[session]?[i].taken = true
  }

  /// A turn ended: what the Mac had taken by then is not waited for any more. A session whose conversation the Mac cannot
  /// read never shows it, and would say 思考中 for good.
  private func turnsEnded(_ next: [RemoteSession]) {
    let busy: Set<SessionStatus> = [.running, .needsYou]
    for session in next where sending[session.id]?.isEmpty == false && !busy.contains(session.status) {
      guard let was = self.session(session.id), busy.contains(was.status) else { continue }
      for i in sending[session.id]?.indices ?? 0..<0 where sending[session.id]?[i].taken == true { sending[session.id]?[i].over = true }
    }
  }

  /// The Mac refused it: it was never sent.
  func failedToSend(_ session: String, id: String) {
    sending[session]?.removeAll { $0.id == id }
  }

  /// The conversation caught up (`stillSending`).
  private func arrived(_ session: String, _ items: [ChatItem], _ now: FeedNow) {
    guard let waiting = sending[session], !waiting.isEmpty else { return }
    // One whose turn is over and that the conversation does not name (a / command) is only kept where there is none.
    let shown = conversation?.feed.items.isEmpty == false
    sending[session] = stillSending(waiting, items: items, queued: now.queued).filter { !($0.over && shown) }
  }

  /// A session to open as soon as the list has it (one just created from the phone).
  var opening: String?
  /// Bumped to go back to the session list (its worktree was archived).
  private(set) var backToList = 0

  func showList() { backToList += 1 }

  @ObservationIgnored private var client: RemoteClient?
  @ObservationIgnored private let activities = LiveActivities()
  /// An answer from the island that did not reach the Mac, shown on the card until that prompt goes.
  @ObservationIgnored private var activityFailure: (prompt: String, text: String)?
  /// A snapshot came since launch (sessions and prompts together); before that (the system just woke the app for a
  /// button) the empty lists would end the Live Activity.
  @ObservationIgnored private var loaded = false
  /// The prompts Wavi has listed, so only a new one lights the island up.
  @ObservationIgnored private var knownPrompts: Set<String> = []

  @ObservationIgnored private let paths = NWPathMonitor()
  @ObservationIgnored private var lastPath: String?
  /// The last thing the Mac said, kept for a cold start without it (PRD F22 v1.220 ④).
  @ObservationIgnored private let cache: PhoneCache
  /// Which folder of the cache is this pairing's (the secret's digest); nil while there is no pairing.
  @ObservationIgnored private var cacheScope: String?

  /// `cache`: where the offline copy of the Mac's list and conversations goes (`PhoneCache.shared` in the app; a test
  /// passes its own folder). `connects`: false leaves the link alone, so a test can hold the app in the state a cold start
  /// without the Mac has.
  init(pairing: Pairing? = PairingStore.load(), cache: PhoneCache = .shared, connects: Bool = true) {
    self.cache = cache
    self.pairing = pairing
    macName = pairing?.macName ?? ""
    if let pairing {
      cacheScope = PhoneCache.scope(pairing)
      restore()
      if connects { connect(pairing) }
    }
    // Wi-Fi ↔ cellular (and Tailscale coming up) changes which of the Mac's addresses can be reached.
    paths.pathUpdateHandler = { [weak self] path in
      let key = "\(path.status == .satisfied) \(path.availableInterfaces.map(\.name).joined(separator: ","))"
      Task { @MainActor in self?.pathChanged(key) }
    }
    paths.start(queue: .main)
  }

  /// What the Mac last said, before it is reached: the list shows as of when it was heard (62B), and a session opens on
  /// the conversation it last showed (62F). Nothing written yet leaves the list empty: 63B3.
  private func restore() {
    guard let cached = cache.sessions(cacheScope) else { return }
    // An exit the Mac was in the middle of (提交 / 合并 / 推送) is stale by definition — it may have finished or failed
    // since; the Mac's snapshot brings it back if it is still running. The rest of the row was true when it was sent.
    sessions = RemoteSessionList(projects: cached.list.projects, sessions: cached.list.sessions.map(\.withoutShip), usage: cached.list.usage)
    heardAt = cached.heardAt
    turnStarts = nextTurnStarts([:], sessions: sessions.sessions)
  }

  /// The state this phone just took: the list, whose pairing's folder it belongs to, and when the Mac sent it.
  @discardableResult
  func cacheSessions(_ list: RemoteSessionList, scope: String?, heardAt: Double?) -> Task<Void, Never>? {
    guard let heardAt else { return nil }
    cache.saveSessions(list, heardAt: heardAt, scope: scope)
    // The prune runs a turn later, off the main actor, with the list as it is now — not whatever the model holds then.
    return Task { await cache.prune(list, scope: scope) }
  }

  /// Writes the list as it was just heard, and drops the cached conversations of sessions the Mac no longer lists (they
  /// cannot be opened again). Everything is taken here, so the work queued below cannot read a newer state.
  private func cacheSessions() {
    cacheSessions(sessions, scope: cacheScope, heardAt: heardAt)
  }

  /// Writes a session's conversation as the phone has it (its newest items, see `PhoneCache.capped`).
  private func cacheConversation(_ session: String, _ conversation: Conversation?) {
    guard let conversation else { return }
    cache.saveConversation(conversation.feed, scope: cacheScope, session: session)
  }

  private func pathChanged(_ key: String) {
    defer { lastPath = key }
    guard let lastPath, lastPath != key else { return }
    client?.networkChanged()
  }

  #if DEBUG
  /// Screenshot tests only: hold the app as if the Mac were connected and had sent these prompts (the repo has no
  /// stand-in Mac).
  func stageForShots(link: LinkState, prompts: [RemotePrompt] = [], feed: FeedUpdate? = nil, terminal: TerminalUpdate? = nil) {
    if let terminal {
      watching = terminal.session
      handle(.terminal(terminal))
    }
    if let feed {
      watching = feed.session
      handle(.feed(feed))
    }
    self.link = link
    self.prompts = prompts
    if case .open = link { heardAt = Date().timeIntervalSince1970 * 1000 }
  }
  #endif

  var isOpen: Bool { if case .open = link { return true } else { return false } }

  /// What the connection line under the titles says.
  var connection: ConnectionWords { connectionWords(link, mac: macName, dropped: dropped) }
  /// The same under the Mac's name, without it.
  var connectionState: String { Wavi.connectionState(link, words: connection, dropped: dropped) }


  /// Folds left open for sessions that are gone are forgotten (PRD v1.243) — judged only by what the Mac says, and only by
  /// a list that has sessions: an empty one (the Mac restarting, a window whose workspace has not loaded) says nothing about
  /// which are gone. UserDefaults is read only when the set of sessions changed since the last list.
  @ObservationIgnored private var foldedIds: Set<String> = []
  private func pruneOpenFolds(_ list: RemoteSessionList) {
    let ids = Set(list.sessions.map(\.id))
    guard !ids.isEmpty, ids != foldedIds else { return }
    foldedIds = ids
    let raw = UserDefaults.standard.string(forKey: FoldOpen.key) ?? ""
    let kept = FoldOpen.pruned(raw, keeping: ids)
    if kept != raw { UserDefaults.standard.set(kept, forKey: FoldOpen.key) }
  }

  func session(_ id: String) -> RemoteSession? { sessions.sessions.first { $0.id == id } }

  /// Just paired.
  func adopt(_ pairing: Pairing) {
    PairingStore.save(pairing)
    self.pairing = pairing
    macName = pairing.macName
    cacheScope = PhoneCache.scope(pairing)
    restore()
    connect(pairing)
  }

  /// 取消配对 (also how a phone the Mac no longer knows starts over).
  func forget() {
    client?.stop()
    client = nil
    clientToken = UUID()
    PairingStore.clear()
    // The list and the conversations are this Mac's: 取消配对 takes them with the pairing, now — before anything else can
    // queue a write for them.
    if let scope = cacheScope { cache.clear(scope) }
    cacheScope = nil
    pairing = nil
    link = .offline(.unknown)
    dropped = false
    sessions = .empty
    turnStarts = [:]
    heardAt = nil
    prompts = []
    receipts = [:]
    openMessages = []
    listed = [:]
    answeredHere = []
    watching = nil
    conversation = nil
    terminal = nil
    loaded = false
    knownPrompts = []
    activityFailure = nil
    syncActivity()
  }

  /// The Mac's addresses and, while it cannot be reached, why each one failed last time.
  var addresses: [(url: String, failure: String?)] {
    let failures = client?.lastFailures ?? [:]
    return (client?.pairing.urls ?? pairing?.urls ?? []).map { ($0, failures[$0]) }
  }

  /// The app came back to the foreground: check the link, and start the Live Activity if the background could not.
  func wake() {
    // 重试 says it is trying (the retries in between keep the reason on screen).
    if case .offline = link { link = .connecting }
    client?.wake()
    syncActivity()
  }

  /// One request to the Mac; `timeout` for the ones that may take longer than the usual 20 s (看板 · GitHub asks gh for
  /// every project, or fetches a PR before answering; a session made from an item waits for the Mac's window).
  func call(_ command: PhoneCommand, timeout: Double = Link.requestSeconds) async -> RemoteResult {
    await client?.request(command, timeout: timeout) ?? .failed(String(localized: "没有连上 Mac"))
  }

  /// The link is open, or opened within `seconds` (the app was just woken in the background).
  func whenOpen(seconds: Double = 8) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !isOpen {
      guard client != nil, Date() < deadline else { return false }
      try? await Task.sleep(for: .milliseconds(200))
    }
    return true
  }

  /// 设置 · 灵动岛和锁屏卡片 was switched: off ends the card and forgets it, on shows the one the sessions call for now.
  func activitySwitchChanged() {
    if LiveActivities.enabled { syncActivity() } else { activities.reset() }
  }

  /// The Live Activity follows the sessions and prompts; `alert` when Wavi just listed a prompt it had not before.
  @discardableResult
  private func syncActivity(alert: Bool = false) -> Task<Void, Never>? {
    guard pairing != nil else { return activities.show(nil, mac: macName) }
    // Nothing heard yet: keep the card as it is, only saying why an answer from it failed.
    guard loaded else {
      guard let failure = activityFailure, var shown = activities.current, shown.prompt == failure.prompt else { return nil }
      shown.failure = failure.text
      return activities.show(shown, mac: macName)
    }
    var state = activityState(sessions: sessions.sessions, prompts: prompts, now: Date().timeIntervalSince1970 * 1000, mac: macName)
    if let failure = activityFailure {
      if state?.prompt == failure.prompt { state?.failure = failure.text } else { activityFailure = nil }
    }
    return activities.show(state, mac: macName, alert: alert)
  }

  /// A button on the island or the Lock Screen (in this process, maybe just woken for it): the link is checked (a
  /// socket from before the app was suspended may be dead without knowing it) and the list fetched, then the answer
  /// sent; the prompt goes at once (Wavi's list follows), or the card says why it did not.
  func answerFromActivity(prompt: String, command: PhoneCommand) async {
    var result = RemoteResult.failed(String(localized: "没有连上 Mac"))
    var target: RemotePrompt?
    if await whenOpen() {
      if !(await refresh(timeout: 4)) {
        client?.networkChanged()
        if await whenOpen() { await refresh(timeout: 4) }
      }
      if isOpen {
        // Taken before the request: the Mac's next list (it may come before the reply) no longer has it.
        target = prompts.first { $0.id == prompt }
        answeredHere.insert(prompt)
        result = await client?.request(command, timeout: 10) ?? result
      }
    }
    if let failure = result.error {
      answeredHere.remove(prompt)
      activityFailure = (prompt, String(failure.prefix(80)))
    } else {
      if let target { answered(target, decision: command.decision) }
      prompts.removeAll { $0.id == prompt }
      knownPrompts.remove(prompt)
    }
    await syncActivity()?.value
  }

  /// The session on screen (nil: back at the list): its newest page, then what is appended. Without a link it opens on
  /// what the cache has, the notice over it saying the conversation is the last one seen (62F).
  func watch(_ session: String?) async {
    if watching != session {
      watching = session
      terminal = nil
      if terminalSize?.session != session { terminalSize = nil }
      if let session {
        let cached = cache.conversation(cacheScope, session)
        conversation = Conversation(feed: cached.map { Feed(start: $0.start, items: $0.items) } ?? Feed(start: 0, items: []),
          total: cached.map { $0.start + $0.items.count } ?? 0, loading: isOpen)
      } else {
        conversation = nil
      }
    }
    let result = await call(.watch(session: session))
    guard let session, watching == session else { return }
    if let page = result.decode(Page.self) {
      conversation = Conversation(feed: Feed(start: page.start, items: page.items), total: page.total, loading: false, now: page.now)
      arrived(session, page.items, page.now)
      cacheConversation(session, conversation)
    } else {
      conversation?.loading = false
    }
    await askTerminal()
  }

  /// The session's page shows its terminal at this size.
  func showTerminal(_ session: String, cols: Int, rows: Int) async {
    terminalSize = (session, cols, rows)
    // Asked before the Mac knows this phone watches the session, `watch` asks once it does.
    if conversation?.loading == false { await askTerminal() }
  }

  /// The app went to the background: the Mac is told nobody watches; what is on screen stays.
  func lookedAway() {
    guard watching != nil else { return }
    away = true
    Task { _ = await call(.watch(session: nil)) }
  }

  func looksAgain() {
    guard away else { return }
    away = false
    // A new link asks by itself (`changed`).
    if isOpen, let watching { Task { await watch(watching) } }
  }

  /// A key of the key row: each goes once the one before it was taken, so they arrive in order.
  func press(_ key: String, in session: String) {
    let before = pressing
    pressing = Task {
      await before?.value
      _ = await call(.terminalKey(session: session, key: key))
    }
  }

  private func askTerminal() async {
    guard isOpen, !away, let size = terminalSize, size.session == watching else { return }
    _ = await call(.terminal(session: size.session, cols: size.cols, rows: size.rows))
  }

  /// The page before what is on screen (scrolled to the top).
  func loadOlder() async {
    guard let session = watching, let now = conversation, !now.loading, now.feed.start > 0 else { return }
    conversation?.loading = true
    let result = await call(.feed(session: session, before: now.feed.start))
    guard watching == session, var current = conversation else { return }
    if let page = result.decode(Page.self) {
      current.feed = prependFeed(current.feed, start: page.start, items: page.items)
      cacheConversation(session, Conversation(feed: current.feed, total: current.total, loading: false))
    }
    current.loading = false
    conversation = current
  }

  struct Page: Codable {
    let items: [ChatItem]
    let start: Int
    let total: Int
    var live: FeedNow.Live? = nil
    var queued: [FeedNow.Queued]? = nil
    var failure: String? = nil
    var starting: Bool? = nil

    var now: FeedNow { FeedNow(live: live, queued: queued ?? [], failure: failure, starting: starting ?? false) }
  }

  struct Snapshot: Codable {
    let projects: [RemoteProject]
    let sessions: [RemoteSession]
    let usage: [RemoteVendorUsage]?
    let prompts: [RemotePrompt]?
  }

  @discardableResult
  func refresh(timeout: Double = Link.requestSeconds) async -> Bool {
    guard let snapshot = await client?.request(.snapshot, timeout: timeout).decode(Snapshot.self) else { return false }
    turnsEnded(snapshot.sessions)
    sessions = RemoteSessionList(projects: snapshot.projects, sessions: snapshot.sessions, usage: snapshot.usage)
    pruneOpenFolds(sessions)
    turnStarts = nextTurnStarts(turnStarts, sessions: sessions.sessions)
    heardAt = Date().timeIntervalSince1970 * 1000
    promptsListed(snapshot.prompts ?? [])
    knownPrompts = Set(prompts.map(\.id))
    loaded = true
    cacheSessions()
    syncActivity()
    return true
  }

  @ObservationIgnored private var clientToken = UUID()

  private func connect(_ pairing: Pairing) {
    client?.stop()
    // A replaced client may still finish a handshake: whatever it says no longer counts.
    let token = UUID()
    clientToken = token
    let client = RemoteClient(
      pairing: pairing,
      onEvent: { [weak self] event in if self?.clientToken == token { self?.handle(event) } },
      onState: { [weak self] state in if self?.clientToken == token { self?.changed(state) } }
    )
    self.client = client
    client.start()
  }

  private func handle(_ event: PhoneEvent) {
    switch event {
    case .hello(let hello):
      macName = hello.name
      guard let pairing, let client else { return }
      let merged = client.setURLs(hello.urls ?? [])
      if merged != pairing.urls || pairing.macName != hello.name {
        let next = Pairing(device: pairing.device, secret: pairing.secret, macName: hello.name, urls: merged)
        self.pairing = next
        PairingStore.save(next)
      }
    case .sessions(let list):
      turnsEnded(list.sessions)
      sessions = list
      pruneOpenFolds(list)
      turnStarts = nextTurnStarts(turnStarts, sessions: list.sessions)
      heardAt = Date().timeIntervalSince1970 * 1000
      cacheSessions()
      syncActivity()
    case .prompts(let list):
      promptsListed(list)
      let ids = Set(list.map(\.id))
      let fresh = !ids.subtracting(knownPrompts).isEmpty
      knownPrompts = ids
      syncActivity(alert: fresh)
    case .terminal(let update):
      guard update.session == watching else { return }
      terminal = (terminal ?? TerminalScreen()).applying(update)
    case .feed(let update):
      guard update.session == watching else { return }
      let feed = applyFeed(conversation?.feed, start: update.start, items: update.items, reset: update.reset ?? false)
      conversation = Conversation(feed: feed, total: feed.start + feed.items.count, loading: false, now: update.now)
      arrived(update.session, update.items, update.now)
      // Words still being written change no item: nothing to write.
      if !update.items.isEmpty || update.reset == true { cacheConversation(update.session, conversation) }
    }
  }

  /// A drop shows only after this: a link back within it never flashes a notice.
  @ObservationIgnored private var grace: Task<Void, Never>?
  @ObservationIgnored private var pendingLink: LinkState?

  private func changed(_ state: LinkState) {
    if case .open = state {
      grace?.cancel()
      grace = nil
      dropped = false
    } else {
      // While it cannot connect, a retry does not flash 正在连接 over the reason.
      if case .connecting = state, case .offline = link { return }
      if grace != nil || isOpen {
        pendingLink = state
        guard grace == nil else { return }
        grace = Task {
          try? await Task.sleep(for: .seconds(2))
          guard !Task.isCancelled, let pending = pendingLink else { return }
          dropped = true
          link = pending
          grace = nil
        }
        return
      }
    }
    link = state
    guard case .open = state else { return }
    Task {
      await refresh()
      // Wavi keeps who watches what per connection: a new one has to say it again.
      if let watching, !away { await watch(watching) }
    }
  }

  /// What the Mac lists this phone as (设置 · 手机).
  static var phoneName: String { UIDevice.current.name }
}
