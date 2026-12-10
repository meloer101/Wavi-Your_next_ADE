// Between a `wavi` request and the window that owns the calling session (src/main/dispatch/broker.ts, PRD F21): each
// call gets an id, goes to that window, and its answer comes back within `wavi`'s wait. Nothing here waits for the user.
// Also remembers each Claude session's cross-session inbox, which `wavi` and the SessionStart hook report, on disk too
// (`InboxStore`, src/main/dispatch/inbox-store.ts): the session may outlive this app run in the pty daemon.
import Foundation
import Synchronization
import WaviKit

/// What the app hands the window that owns a session: an agent ran `wavi`.
public struct DispatchRequest: Hashable, Sendable {
  public let callId: String
  /// The calling session (from its WAVI_DIR; the token was checked).
  public let sessionId: String
  public let command: WaviCommand
  /// Epoch ms after which `wavi` has been told Wavi did not answer: the window must not act on it any more.
  public let deadline: Double
}

/// Claude's cross-session inboxes on disk (`<userData>/dispatch/inboxes.json`, 0600): tokens, never logged.
public struct InboxStore: Sendable {
  public let file: String

  public init(file: String) { self.file = file }

  /// What was saved, entries that are not inboxes left out; empty when there is no file or it is not a JSON object.
  /// Nil when the file is there but could not be read: it may hold inboxes, so it must not be written over.
  public func load() -> JSONObject? {
    let text: String?
    do {
      text = try AtomicFile.read(file)
    } catch {
      FileHandle.standardError.write(Data("[dispatch] could not read the inboxes\n".utf8))
      return nil
    }
    var inboxes = JSONObject()
    guard let text, let raw = OrderedJSON.parse(text)?.object else { return inboxes }
    for (sessionId, value) in raw.entries {
      if let inbox = ClaudeInbox.parse(value), Dispatch.isSessionIdText(sessionId) { inboxes[sessionId] = inbox.json }
    }
    return inboxes
  }

  /// Written whole to a temporary file (0600) and renamed into place.
  public func save(_ inboxes: JSONObject) {
    do {
      try FileManager.default.createDirectory(
        atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let tmp = file + ".tmp"
      try WaviRequestServer.writePrivate(OrderedJSON.object(inboxes).stringify(), to: tmp)
      // The mode applies only to a file being made: a temporary file left by a crash keeps its own.
      chmod(tmp, 0o600)
      try AtomicFile.rename(from: tmp, to: file)
    } catch {
      FileHandle.standardError.write(Data("[dispatch] could not save the inboxes\n".utf8))
    }
  }
}

public final class DispatchBroker<Owner: Hashable & Sendable>: Sendable {
  public typealias OwnerOf = @Sendable (String) -> Owner?
  public typealias Send = @Sendable (Owner, DispatchRequest) -> Void

  /// Under `wavi`'s own wait, so its answer is ours, not its timeout.
  static var answerSlackMs: Int { 700 }
  static var deadlineMarginMs: Int { 300 }

  private let ownerOf: OwnerOf
  private let send: Send
  private let answerMs: Int?
  private let store: InboxStore?
  private let now: @Sendable () -> Double

  private struct Call {
    let owner: Owner
    let resume: CheckedContinuation<WaviResult, Never>
  }
  private struct State {
    var calls: [String: Call] = [:]
    /// sessionId → `{ socket, token }`, in JavaScript's key order (what the file holds).
    var kept = JSONObject()
    /// Whether what was saved is in `kept`; until then nothing is written over the file.
    var read = false
  }
  private let state = Mutex(State())

  public init(
    ownerOf: @escaping OwnerOf, send: @escaping Send, answerMs: Int? = nil, store: InboxStore? = nil,
    now: @escaping @Sendable () -> Double = WallClock.milliseconds
  ) {
    self.ownerOf = ownerOf
    self.send = send
    self.answerMs = answerMs
    self.store = store
    self.now = now
  }

  /// Read on first use, and again at the next use when the file could not be read; what was reported meanwhile wins.
  private func withInboxes<T>(_ body: (inout State) -> T) -> T {
    state.withLock { s in
      if !s.read, let store, let saved = store.load() {
        for (id, inbox) in saved.entries where s.kept[id] == nil { s.kept[id] = inbox }
        s.read = true
      }
      return body(&s)
    }
  }

  private func save(_ s: State) {
    if s.read { store?.save(s.kept) }
  }

  /// Claude's cross-session inbox of this session.
  public func inbox(of sessionId: String) -> ClaudeInbox? {
    withInboxes { ClaudeInbox.parse($0.kept[sessionId]) }
  }

  public func setInbox(_ sessionId: String, _ inbox: ClaudeInbox) {
    withInboxes { s in
      // Every `wavi` call brings it again: only a change is written.
      guard ClaudeInbox.parse(s.kept[sessionId]) != inbox else { return }
      s.kept[sessionId] = inbox.json
      save(s)
    }
  }

  /// The session's process ended, or a new one takes its id: the inbox was the old one's.
  public func forgetInbox(_ sessionId: String) {
    withInboxes { s in
      guard s.kept[sessionId] != nil else { return }
      s.kept[sessionId] = nil
      save(s)
    }
  }

  /// Forgets every session but those the daemon lists with a process still running.
  public func keepInboxes(running: Set<String>) {
    withInboxes { s in
      let gone = s.kept.keys.filter { !running.contains($0) }
      guard !gone.isEmpty else { return }
      for id in gone { s.kept[id] = nil }
      save(s)
    }
  }

  public func call(_ call: WaviCall) async -> WaviResult {
    if let inbox = call.inbox { setInbox(call.sessionId, inbox) }
    guard let owner = ownerOf(call.sessionId) else {
      return .fail(
        .waviUnavailable, "No Wavi window has this session open right now. Try again later, or ask the user.")
    }
    let callId = Self.randomHex(bytes: 12)
    let answerMs = self.answerMs ?? call.command.responseMs - Self.answerSlackMs
    // A little before our own timeout, so the window stops before we tell `wavi` it did not answer.
    let deadline = now() + Double(answerMs - Self.deadlineMarginMs)
    return await withCheckedContinuation { resume in
      state.withLock { $0.calls[callId] = Call(owner: owner, resume: resume) }
      Task {
        try? await Task.sleep(for: .milliseconds(answerMs))
        self.finish(callId, owner: nil) {
          .fail(.waviUnavailable, "Wavi did not answer in time; nothing was done. Try again in a moment.")
        }
      }
      send(owner, DispatchRequest(callId: callId, sessionId: call.sessionId, command: call.command, deadline: deadline))
    }
  }

  /// The window's answer to a request it was sent; ignored unless it comes from the window that was asked.
  public func answer(owner: Owner, callId: String, raw: OrderedJSON?) {
    finish(callId, owner: owner) {
      Dispatch.parseWaviResult(raw) ?? .fail(.failed, "Wavi gave an answer it could not read.")
    }
  }

  public func answer(owner: Owner, callId: String, result: WaviResult) {
    finish(callId, owner: owner) { result }
  }

  /// Resolves a call once; `owner` nil is the timeout.
  private func finish(_ callId: String, owner: Owner?, _ result: () -> WaviResult) {
    let call = state.withLock { s -> Call? in
      guard let call = s.calls[callId], owner == nil || call.owner == owner else { return nil }
      s.calls[callId] = nil
      return call
    }
    call?.resume.resume(returning: result())
  }

  static func randomHex(bytes count: Int) -> String {
    var bytes = [UInt8](repeating: 0, count: count)
    for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
    return bytes.map { String(format: "%02x", $0) }.joined()
  }
}
