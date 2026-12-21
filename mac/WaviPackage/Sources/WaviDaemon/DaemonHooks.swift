// The daemon's hook endpoint, ported from src/pty-daemon/hooks.ts (PRD §6.8). Agents keep TR_HOOK_SOCK / TR_HOOK_TOKEN
// for life, so the socket lives with the daemon (stable path, persisted token) rather than with an app run. A hook for a
// session the app is attached to is relayed to the app; otherwise it is answered at once (the agent is never slowed)
// and kept in the session's journal for the next attach.
import CryptoKit
import Darwin
import Foundation
import WaviKit

let journalLimit = 64
/// Larger payloads are journaled without their body (status only needs the event and small fields).
let journalPayloadMaxChars = 64 * 1024
/// Events where only the newest one is worth replaying.
private let latestOnly: Set<String> = ["StatusLine", "WaviInbox"]

/// A whole number of milliseconds from the environment when it is at least 100 (`Number(env) >= 100 ? … : fallback`).
func environmentMs(_ name: String, default fallback: Int) -> Int {
  guard let text = ProcessInfo.processInfo.environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
    let value = Double(text), value >= 100, value < Double(Int.max)
  else { return fallback }
  return Int(value)
}

/// `Date.now()`.
func epochMs() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }

/// Bounded per-session record of hook events nobody was attached to receive.
@MainActor
final class HookJournal {
  private var entries: [String: [HookJournalEntry]] = [:]

  func record(_ sessionId: String, event: String, agent: String, payload: OrderedJSON, at: Double) {
    let kept: JSONValue = payload.stringify().utf16.count > journalPayloadMaxChars ? .null : JSONValue(payload)
    // The statusLine relay posts every second or two during a turn; only the newest reading is worth replaying, and it
    // must not push the turn's real events out of the bounded journal. Claude's inbox: the last one is the one.
    var list = (entries[sessionId] ?? []).filter { !latestOnly.contains(event) || $0.event != event }
    list.append(HookJournalEntry(event: event, agent: agent, payload: kept, at: at))
    // A long turn after the inbox was reported must not push it out: nothing reports it again.
    while list.count > journalLimit { list.remove(at: list.first?.event == "WaviInbox" ? 1 : 0) }
    entries[sessionId] = list
  }

  /// Hands the entries over (oldest first) and forgets them.
  func take(_ sessionId: String) -> [HookJournalEntry] {
    entries.removeValue(forKey: sessionId) ?? []
  }

  /// A spawn is a new process under the id: what the old one's hooks said is not about it.
  func onRequest(_ request: HostRequest) {
    switch request {
    case .spawn(let spawn): entries[spawn.id] = nil
    case .pipeSpawn(let spawn): entries[spawn.id] = nil
    default: break
    }
  }

  /// Drops journals of sessions that are gone.
  func retain(_ live: Set<String>) {
    for id in entries.keys where !live.contains(id) { entries[id] = nil }
  }

  /// Everything the journal holds, for the live upgrade's checkpoint.
  func snapshot() -> [String: [HookJournalEntry]] { entries }

  func restore(_ saved: [String: [HookJournalEntry]]) { entries = saved }
}

struct RelayReply {
  var status: Int
  var body: String
}

/// The token in `path` when it is one we wrote (48 hex digits); otherwise a new one, written atomically (0600). Throws
/// when it cannot be written, as the TS daemon's `writeFileSync` / `renameSync` throw.
func readOrCreateHookToken(_ path: String) throws -> String {
  if let text = try? String(contentsOfFile: path, encoding: .utf8) {
    let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if token.wholeMatch(of: /[0-9a-f]{48}/) != nil { return token }
  }
  var random = [UInt8](repeating: 0, count: 24)
  arc4random_buf(&random, random.count)
  let token = random.map { String(format: "%02x", $0) }.joined()
  let tmp = "\(path).\(getpid()).tmp"
  func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  // A new file only: never write through a name someone else put there.
  let fd = open(tmp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
  guard fd >= 0 else { throw failure() }
  let bytes = Array(token.utf8)
  let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  let closed = close(fd)
  guard written == bytes.count, closed == 0 else {
    let error = failure()
    unlink(tmp)
    throw error
  }
  guard rename(tmp, path) == 0 else {
    let error = failure()
    unlink(tmp)
    throw error
  }
  return token
}

/// `<dir>/hooks` for the hook socket, or a fixed-length /tmp directory when that path is too long (`hookDirFor`).
func hookDir(for dir: String, uid: uid_t) -> String {
  let preferred = (dir as NSString).appendingPathComponent("hooks")
  if ((preferred as NSString).appendingPathComponent(hookSocketName)).utf8.count <= 103 { return preferred }
  let hash = SHA256.hash(data: Data(dir.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12)
  return "/tmp/tr-\(uid)-ptyh-\(hash)"
}

@MainActor
final class DaemonHooks {
  let journal = HookJournal()
  let token: String
  let socketDir: String
  private let checkIntervalMs = environmentMs("TR_HOOKS_CHECK_MS", default: 30_000)
  /// Whether the daemon hosts this session at all (anything else is a foreign caller: 404).
  private let known: (String) -> Bool
  /// Relays to the attached app; false when no app is attached to this session (then the hook is journaled).
  private let relay: (HookRequest, @escaping (RelayReply) -> Void) -> Bool
  /// The dispatch host while no app is attached: sees the hook (status, inbox, Pi messages) with the journal entry's
  /// time and returns the hook's answer when dispatch itself answers it (`WaviMessages`); nil otherwise.
  var onHook: ((HookRequest, OrderedJSON, Double) -> String?)?
  private var server: HookServer?
  private var timer: DispatchSourceTimer?

  init(
    socketDir: String, tokenPath: String, known: @escaping (String) -> Bool,
    relay: @escaping (HookRequest, @escaping (RelayReply) -> Void) -> Bool
  ) throws {
    self.socketDir = socketDir
    token = try readOrCreateHookToken(tokenPath)
    self.known = known
    self.relay = relay
  }

  var socketPath: String { (socketDir as NSString).appendingPathComponent(hookSocketName) }
  var running: Bool { server != nil }
  /// The listening hook socket's descriptor and file identity, for the live upgrade's checkpoint.
  var listeningDescriptor: Int32? { server?.listeningDescriptor }
  var socketIdentity: (dev: dev_t, ino: ino_t)? { server?.socketIdentity }

  func start() throws {
    try restart()
    startTimer()
  }

  /// Takes over the hook socket of the previous daemon process across an in-place upgrade: the listening descriptor
  /// came through execve, the socket file is still in place, and the journal is the one from the checkpoint.
  func adopt(
    fd: Int32, socketPath: String, identity: (dev: dev_t, ino: ino_t)?, journal saved: [String: [HookJournalEntry]]
  ) throws {
    timer?.cancel()
    timer = nil
    server?.close()
    server = nil
    journal.restore(saved)
    server = try HookServer(
      token: token, adopting: fd, socketPath: socketPath, identity: identity
    ) { [weak self] request, respond in
      guard let self else { return respond(.body("")) }
      handle(request, respond)
    }
    startTimer()
  }

  private func startTimer() {
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + .milliseconds(checkIntervalMs), repeating: .milliseconds(checkIntervalMs))
    timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.check() } }
    timer.resume()
    self.timer = timer
  }

  func stop() {
    timer?.cancel()
    timer = nil
    server?.close()
    server = nil
  }

  private func check() {
    if server != nil && probeUnix(socketPath) { return }
    log("hook socket is not reachable; restarting it")
    do {
      try restart()
    } catch {
      log("could not restart the hook socket \(error)")
    }
  }

  private func restart() throws {
    server?.close()
    server = nil
    server = try HookServer(socketDir: socketDir, token: token) { [weak self] request, respond in
      guard let self else { return respond(.body("")) }
      handle(request, respond)
    }
  }

  private func handle(_ raw: HookRequest, _ respond: @escaping (HookResponse) -> Void) {
    guard known(raw.sessionId) else { return respond(.unknownSession) }
    // Clipped before it reaches the socket every terminal's output shares (a Read's file, a Write's contents).
    var request = raw
    request.payload = raw.payload.map(trimHookPayload)
    let relayed = relay(request) { reply in respond(reply.status == 404 ? .unknownSession : .body(reply.body)) }
    guard !relayed else { return }
    let at = epochMs()
    let hosted = onHook?(request, request.payload ?? .null, at)
    // The Pi extension polls with WaviMessages: the daemon answers it from its Pi inbox while hosting.
    if request.event == "WaviMessages" {
      return respond(.body(hosted ?? ""))
    }
    // Dispatch tool calls (PRD F21) need an app to answer now; journaling one would replay it much later. The inbox is
    // a fact about the process, not a call: the app records it at the next attach.
    if request.event.hasPrefix("Wavi") && request.event != "WaviInbox" { return respond(.body("")) }
    journal.record(
      request.sessionId, event: request.event, agent: request.agent, payload: request.payload ?? .null, at: at)
    respond(.body(""))
  }
}
