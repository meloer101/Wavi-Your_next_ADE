// A session's conversation for the phone (PRD F22, Figma 45C), pages on request and what changes pushed to the phones
// watching it. A GUI session's is what the window shows of it, whatever its agent (`gui`; design
// docs/prd/2026-12-22-design-phone-every-agent.md); a terminal session's is its transcript, read incrementally into
// chat items (WaviKit's ChatParser) while a phone looks at it. The file side is the port of src/main/remote/feed.ts; the
// caller says where each session's transcript is.
import Darwin
import Foundation
import WaviKit

public struct FeedSource: Hashable, Sendable {
  public var agent: CliAgent
  public var path: String

  public init(agent: CliAgent, path: String) {
    self.agent = agent
    self.path = path
  }
}

/// A watch on one file; `close` stops it.
public protocol FeedWatch: Sendable {
  func close()
}

public actor FeedHub {
  /// `now`: what a GUI session's conversation holds besides its items (`RemoteGuiFeed.now`).
  public struct Page: Sendable {
    public var items: [ChatItem]
    public var start: Int
    public var total: Int
    public var now: [(String, OrderedJSON)] = []
  }

  /// A first read of a long transcript starts this far from its end (older turns are not on a phone screen anyway).
  static let firstReadBytes = 32 * 1024 * 1024
  static let chunkBytes = 4 * 1024 * 1024
  /// A file watch fires per write; one read per burst.
  static let settle: Duration = .milliseconds(120)
  /// How long a first page waits for the window (`firstPage`).
  static let handOver: Duration = .milliseconds(500)

  public typealias WatchFile = @Sendable (_ path: String, _ onChange: @escaping @Sendable () -> Void) -> FeedWatch?

  private final class Reader {
    let source: FeedSource
    var parser: ChatParser
    var offset = -1
    /// The bytes of a line not yet ended, and of a character cut by a chunk.
    var carry = Data()
    /// The file shrank and was read again from the start: the watchers get everything anew.
    var reset: Bool
    var watchers: [String]
    var watcher: FeedWatch?
    var timer: Task<Void, Never>?

    init(source: FeedSource, parser: ChatParser, reset: Bool, watchers: [String]) {
      self.source = source
      self.parser = parser
      self.reset = reset
      self.watchers = watchers
    }
  }

  private let sourceOf: @Sendable (String) -> FeedSource?
  private let push: @Sendable (_ connectionId: String, _ event: OrderedJSON) -> Void
  private let watchFile: WatchFile
  /// The sessions phones look at changed: the window hands over the GUI ones among them (`gui`).
  private let onWatched: @Sendable (Set<String>) -> Void
  private let lang: Lang
  private var readers: [String: Reader] = [:]
  /// Which session each connection watches.
  private var watching: [String: String] = [:]
  /// Connections watching a session whose transcript is not known yet (its agent has not started), in arrival order.
  private var pending: [String: [String]] = [:]
  /// The watched GUI sessions' conversations as the window last had them, and those drawn from it: once a session is, it
  /// is no longer read from its transcript.
  private var guis: [String: RemoteGuiFeed] = [:]
  private var shown: Set<String> = []
  /// The order `pending` got its sessions (a JavaScript Map's), for `retry`.
  private var pendingOrder: [String] = []

  public init(
    sourceOf: @escaping @Sendable (String) -> FeedSource?,
    push: @escaping @Sendable (_ connectionId: String, _ event: OrderedJSON) -> Void,
    lang: Lang, watchFile: WatchFile? = nil, onWatched: @escaping @Sendable (Set<String>) -> Void = { _ in }
  ) {
    self.sourceOf = sourceOf
    self.push = push
    self.lang = lang
    self.watchFile = watchFile ?? FileChangeWatch.start
    self.onWatched = onWatched
  }

  /// A page of the session's items ending before `before` (the newest page without it): items, the index of the first
  /// and how many there are; nil when there is no transcript.
  public func page(_ sessionId: String, before: Int? = nil) -> Page? {
    let gui = guis[sessionId]
    if let gui, shown.contains(sessionId) { return Self.page(gui.items, before: before, now: gui.now) }
    guard let reader = readerFor(sessionId) else { return nil }
    let primed = reader.offset >= 0
    let changed = readMore(reader)
    // What this read found is news to the phones already watching (a first read is not: they get it as this page).
    if primed { publish(sessionId, reader, changed) }
    let page = Self.page(reader.parser.items, before: before, now: gui?.now ?? [])
    release(sessionId)
    return page
  }

  /// The first page for a phone that just opened the session. One with no transcript waits for the window to hand its
  /// conversation over (it does so at once, for a GUI session), so the phone does not open on an empty page.
  public func firstPage(_ sessionId: String) async -> Page? {
    let deadline = ContinuousClock.now + Self.handOver
    while true {
      if let page = page(sessionId) { return page }
      if ContinuousClock.now >= deadline { return nil }
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  private static func page(_ items: [ChatItem], before: Int?, now: [(String, OrderedJSON)]) -> Page {
    let end = min(before ?? items.count, items.count)
    let start = max(0, end - Remote.Limits.feedPage)
    return Page(
      items: TranscriptChat.forPhone(items[start..<max(start, end)]), start: start, total: items.count, now: now)
  }

  /// A watched GUI session's conversation, each time it changes. Until it has something to show, a session whose
  /// transcript is known keeps the conversation read from there.
  public func gui(_ sessionId: String, _ feed: RemoteGuiFeed) {
    let watchers = watching.filter { $0.value == sessionId }.map(\.key)
    guard !watchers.isEmpty else { return }
    var feed = feed
    let before = guis[sessionId]
    // An agent starting again reads its conversation back: what was there stays until it has.
    if feed.starting, feed.items.isEmpty, let before { feed.items = before.items }
    guard feed != before else { return }
    guis[sessionId] = feed
    let wasShown = shown.contains(sessionId)
    let empty = feed.items.isEmpty && feed.live == nil && feed.queued.isEmpty
    guard wasShown || !empty || readers[sessionId] == nil else {
      // Its transcript is what the phones have: only what is not items goes with it, once they have its first page.
      guard let reader = readers[sessionId], reader.offset >= 0, !reader.reset else { return }
      send(Self.feedEvent(sessionId, items: [], start: reader.parser.items.count, now: feed.now), to: watchers)
      return
    }
    shown.insert(sessionId)
    setPending(sessionId, nil)
    dispose(sessionId)
    let items = feed.items
    let old = wasShown ? before?.items ?? [] : []
    let same = zip(old, items).prefix { $0 == $1 }.count
    // Cut back to before the newest page (a rewind), a phone may have nothing left: it gets the newest page anew.
    let reset =
      !wasShown || items.count - same > Remote.Limits.feedPage || same < old.count - Remote.Limits.feedPage
    let start = reset ? max(0, items.count - Remote.Limits.feedPage) : same
    let event = Self.feedEvent(
      sessionId, items: TranscriptChat.forPhone(items[start...]), start: start, reset: reset ? true : nil,
      now: feed.now)
    send(event, to: watchers)
  }

  private func send(_ event: OrderedJSON, to connections: [String]) { for id in connections { push(id, event) } }

  /// The connection now looks at `sessionId` (nil: at the list).
  public func watch(_ connectionId: String, _ sessionId: String?) {
    let previous = watching[connectionId]
    if previous == sessionId { return }
    defer { onWatched(Set(watching.values)) }
    if let previous {
      watching[connectionId] = nil
      readers[previous]?.watchers.removeAll { $0 == connectionId }
      if var waiting = pending[previous] {
        waiting.removeAll { $0 == connectionId }
        setPending(previous, waiting.isEmpty ? nil : waiting)
      }
      release(previous)
      if !watching.values.contains(previous) {
        guis[previous] = nil
        shown.remove(previous)
      }
    }
    guard let sessionId else { return }
    watching[connectionId] = sessionId
    if shown.contains(sessionId) { return }
    guard let reader = readerFor(sessionId) else {
      var waiting = pending[sessionId] ?? []
      if !waiting.contains(connectionId) { waiting.append(connectionId) }
      setPending(sessionId, waiting)
      return
    }
    if !reader.watchers.contains(connectionId) { reader.watchers.append(connectionId) }
    if reader.watcher == nil { reader.watcher = startWatch(reader.source.path, sessionId) }
  }

  /// The connection closed.
  public func drop(_ connectionId: String) { watch(connectionId, nil) }

  /// A hook of the session fired: something may have been appended (a file watch can miss writes), or it moved to
  /// another file.
  public func nudge(_ sessionId: String) {
    if shown.contains(sessionId) { return }
    if (readers[sessionId]?.watchers.isEmpty ?? true) && pending[sessionId] == nil { return }
    _ = readerFor(sessionId)
    schedule(sessionId)
  }

  /// Where sessions' transcripts are may have changed (the window's list): serve the phones still waiting for one.
  public func retry() {
    for sessionId in pendingOrder { nudge(sessionId) }
  }

  public func stop() {
    for id in Array(readers.keys) { dispose(id) }
    watching = [:]
    pending = [:]
    pendingOrder = []
    guis = [:]
    shown = []
    onWatched([])
  }

  // MARK: -

  private func setPending(_ sessionId: String, _ waiting: [String]?) {
    if let waiting {
      if pending[sessionId] == nil { pendingOrder.append(sessionId) }
      pending[sessionId] = waiting
    } else {
      pending[sessionId] = nil
      pendingOrder.removeAll { $0 == sessionId }
    }
  }

  private func startWatch(_ path: String, _ sessionId: String) -> FeedWatch? {
    watchFile(path) { [weak self] in
      guard let self else { return }
      Task { await self.schedule(sessionId) }
    }
  }

  private func newParser(_ agent: CliAgent) -> ChatParser {
    TranscriptChat.createChatParser(agent, lang: lang, now: { WallClock.milliseconds() })
  }

  private func readerFor(_ sessionId: String) -> Reader? {
    let source = sourceOf(sessionId)
    let existing = readers[sessionId]
    if let existing, let source, existing.source.path == source.path { return existing }
    guard let source else { return existing }
    // A new file (the conversation was cleared or resumed into another one, or the agent started for phones that were
    // waiting): start over and tell the watchers; their next push is the newest page.
    let watchers = existing?.watchers ?? pending[sessionId] ?? []
    setPending(sessionId, nil)
    if existing != nil { dispose(sessionId) }
    let reader = Reader(source: source, parser: newParser(source.agent), reset: !watchers.isEmpty, watchers: watchers)
    readers[sessionId] = reader
    if !watchers.isEmpty {
      reader.watcher = startWatch(source.path, sessionId)
      for id in watchers {
        push(id, Self.feedEvent(sessionId, items: [], start: 0, reset: true))
      }
    }
    return reader
  }

  private func release(_ sessionId: String) {
    if let reader = readers[sessionId], reader.watchers.isEmpty { dispose(sessionId) }
  }

  private func dispose(_ sessionId: String) {
    guard let reader = readers[sessionId] else { return }
    reader.watcher?.close()
    reader.timer?.cancel()
    readers[sessionId] = nil
  }

  private func schedule(_ sessionId: String) {
    guard let reader = readers[sessionId] else { return }
    reader.timer?.cancel()
    let id = ObjectIdentifier(reader)
    reader.timer = Task {
      try? await Task.sleep(for: Self.settle)
      if !Task.isCancelled { self.settled(sessionId, id) }
    }
  }

  private func settled(_ sessionId: String, _ id: ObjectIdentifier) {
    guard let reader = readers[sessionId], ObjectIdentifier(reader) == id else { return }
    reader.timer = nil
    publish(sessionId, reader, readMore(reader))
  }

  static func feedEvent(
    _ sessionId: String, items: [ChatItem], start: Int, reset: Bool? = nil, now: [(String, OrderedJSON)] = []
  ) -> OrderedJSON {
    var data: [(String, OrderedJSON)] = [
      ("session", .string(sessionId)), ("items", .array(items.map(\.json))), ("start", .number(Double(start))),
    ]
    if let reset { data.append(("reset", .bool(reset))) }
    data += now
    return .object(JSONObject([("event", .string("feed")), ("data", .object(JSONObject(data)))]))
  }

  private func publish(_ sessionId: String, _ reader: Reader, _ changed: [Int]) {
    guard readers[sessionId] === reader else { return }
    if reader.reset {
      reader.reset = false
      let all = reader.parser.items
      let items = TranscriptChat.forPhone(all.suffix(Remote.Limits.feedPage))
      let event = Self.feedEvent(
        sessionId, items: items, start: all.count - items.count, reset: true, now: guis[sessionId]?.now ?? [])
      for id in reader.watchers { push(id, event) }
      return
    }
    guard let start = changed.min() else { return }
    let event = Self.feedEvent(
      sessionId, items: TranscriptChat.forPhone(reader.parser.items[start...]), start: start,
      now: guis[sessionId]?.now ?? [])
    for id in reader.watchers { push(id, event) }
  }

  /// Reads what was appended since the last read; returns the indexes of items added or changed, ascending.
  private func readMore(_ reader: Reader) -> [Int] {
    var info = stat()
    guard stat(reader.source.path, &info) == 0 else { return [] }
    let size = Int(info.st_size)
    // The file shrank (rewritten): read it again from the start, into a fresh parser.
    if reader.offset >= 0 && size < reader.offset {
      reader.parser = newParser(reader.source.agent)
      reader.offset = 0
      reader.carry = Data()
      reader.reset = true
    }
    if reader.offset < 0 { reader.offset = max(0, size - Self.firstReadBytes) }
    // A first read that starts inside the file starts inside a line: that line is dropped.
    var first = reader.offset > 0 && reader.parser.items.isEmpty && reader.carry.isEmpty
    if size == reader.offset { return [] }
    guard let handle = FileHandle(forReadingAtPath: reader.source.path) else { return [] }
    defer { try? handle.close() }
    var changed = Set<Int>()
    while reader.offset < size {
      let length = min(Self.chunkBytes, size - reader.offset)
      guard (try? handle.seek(toOffset: UInt64(reader.offset))) != nil,
        let chunk = try? handle.read(upToCount: length), !chunk.isEmpty
      else { break }
      reader.offset += chunk.count
      // Lines end at a newline byte, which never occurs inside a UTF-8 character: what follows the last one (a line
      // still being written, or a character cut by the chunk) waits for the next read, as Node's StringDecoder keeps it.
      var bytes = reader.carry + chunk
      var lines: [Data] = []
      while let newline = bytes.firstIndex(of: 0x0A) {
        lines.append(bytes[bytes.startIndex..<newline])
        bytes = bytes[(newline + 1)...]
      }
      reader.carry = Data(bytes)
      if first {
        if !lines.isEmpty { lines.removeFirst() }
        first = false
      }
      for line in lines {
        for index in reader.parser.push(String(decoding: line, as: UTF8.self)) { changed.insert(index) }
      }
    }
    return changed.sorted()
  }
}

/// A watch on one file with a kqueue vnode source (what Node's `fs.watch` uses for a file on macOS).
final class FileChangeWatch: FeedWatch, @unchecked Sendable {
  private let source: DispatchSourceFileSystemObject

  private init(source: DispatchSourceFileSystemObject) { self.source = source }

  static let start: FeedHub.WatchFile = { path, onChange in
    let fd = Darwin.open(path, O_EVTONLY)
    guard fd >= 0 else { return nil }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke],
      queue: DispatchQueue(label: "app.wavi.feed-watch"))
    source.setEventHandler(handler: onChange)
    source.setCancelHandler { Darwin.close(fd) }
    source.resume()
    return FileChangeWatch(source: source)
  }

  func close() { source.cancel() }
}
