// Dispatch while no app is attached (docs/prd/2026-12-20-design-dispatch-in-daemon.md P2a): the daemon answers
// `wavi ls`, refuses `wavi run` (needs the app), turns a dispatched child's Stop hook into a report delivered to its
// dispatcher's terminal, hands its state to the app on hello, and keeps its idle timer up while a report waits.
import CryptoKit
import Darwin
import Foundation
import Synchronization
import Testing
import WaviCore
import WaviKit

@testable import WaviDaemon

// MARK: - Helpers

private func ddWorkspaceJSON(
  projectRoot: String, sessions: [[String: Any]], leaders: [String: String] = [:], dispatch: [String: Any]? = nil
) -> Data {
  var file: [String: Any] = [
    "version": 2,
    "projects": [["id": "p1", "name": "Project", "rootPath": projectRoot]],
    "worktrees": [
      ["id": "w-main", "projectId": "p1", "branch": "main", "path": projectRoot, "isMain": true]
    ],
    "sessions": sessions,
  ]
  if !leaders.isEmpty { file["leaderSessions"] = leaders }
  if let dispatch { file["dispatch"] = dispatch }
  return try! JSONSerialization.data(withJSONObject: file)
}

private func ddHeldText(_ text: String) -> [String: Any] {
  [
    "confirms": [], "queues": [:],
    "held": [
      "s-lead": [["kind": "message", "key": "k-1", "title": "Held", "text": text]]
    ],
  ]
}

private func ddDaemonState(_ profile: String) -> OrderedJSON? {
  let path = profile + "/dispatch/daemon-state.json"
  guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
  return OrderedJSON.parse(text)
}

private func ddSession(
  id: String, kind: String = "claude", title: String, dispatchedBy: String? = nil, dispatchTask: String? = nil,
  agentSessionId: String? = nil
) -> [String: Any] {
  var session: [String: Any] = [
    "id": id, "worktreeId": "w-main", "kind": kind, "title": title, "startedAt": 1_000, "lastActivityAt": 1_000,
  ]
  if let dispatchedBy { session["dispatchedBy"] = dispatchedBy }
  if let dispatchTask { session["dispatchTask"] = dispatchTask }
  if let agentSessionId { session["agentSessionId"] = agentSessionId }
  return session
}

private func ddProfile(_ daemonDir: String) -> String { (daemonDir as NSString).deletingLastPathComponent }

private func ddRequestsRoot(_ profile: String) -> String {
  let digest = SHA256.hash(data: Data(profile.utf8)).map { String(format: "%02x", $0) }.joined().prefix(10)
  return "/private/tmp/wavi-\(getuid())-\(digest)"
}

private func ddWait(_ timeout: Double, _ ready: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if ready() { return true }
    usleep(20_000)
  }
  return ready()
}

private struct DDResponse {
  var ok: Bool
  var failure: String?
  var text: String
  var raw: OrderedJSON
}

/// Sends one `wavi` request file to the daemon (as WaviCli does) and waits for its answer file.
private func ddRequest(
  profile: String, session: String, secret: String, command: WaviCommand, timeout: Double = 8
) throws -> DDResponse {
  let root = ddRequestsRoot(profile)
  let dir = root + "/" + session
  try FileManager.default.createDirectory(atPath: dir + "/req", withIntermediateDirectories: true)
  try FileManager.default.createDirectory(atPath: dir + "/res", withIntermediateDirectories: true)
  let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  let token = Dispatch.waviToken(secret: secret, sessionId: session)
  let body = "{\"token\":\"\(token)\",\"command\":\(command.json.stringify())}"
  let tmp = dir + "/req/." + id + ".tmp"
  try Data(body.utf8).write(to: URL(fileURLWithPath: tmp))
  let request = dir + "/req/" + id + ".json"
  guard rename(tmp, request) == 0 else { throw POSIXError(.EIO) }
  let answer = dir + "/res/" + id + ".json"
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if let data = FileManager.default.contents(atPath: answer) {
      try? FileManager.default.removeItem(atPath: answer)
      let raw = OrderedJSON.parse(String(decoding: data, as: UTF8.self)) ?? .null
      return DDResponse(
        ok: raw["ok"] == .bool(true), failure: raw["failure"]?.string, text: raw["text"]?.string ?? "", raw: raw)
    }
    usleep(20_000)
  }
  throw POSIXError(.ETIMEDOUT)
}

private func ddSecret(_ profile: String) throws -> String {
  let path = profile + "/dispatch/secret"
  guard ddWait(5, { FileManager.default.fileExists(atPath: path) }),
    let text = try? String(contentsOfFile: path, encoding: .utf8)
  else { throw POSIXError(.ENOENT) }
  return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// One hook POST to the daemon's hook socket; its HTTP status.
private func ddPostHook(
  _ daemon: RunningDaemon, event: String, session: String, agent: String = "claude", body: String = "{}"
) throws -> Int {
  let tokenPath = daemon.dir + "/hook-token"
  guard ddWait(5, { FileManager.default.fileExists(atPath: tokenPath) }),
    let token = try? String(contentsOfFile: tokenPath, encoding: .utf8)
  else { throw POSIXError(.ENOENT) }
  let socketPath = hookDir(for: daemon.dir, uid: getuid()) + "/" + hookSocketName
  guard ddWait(5, { FileManager.default.fileExists(atPath: socketPath) }) else { throw POSIXError(.ENOENT) }
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { throw POSIXError(.EIO) }
  defer { close(fd) }
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &address.sun_path) { raw in
    for (i, byte) in Array(socketPath.utf8).enumerated() { raw[i] = byte }
  }
  let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  guard connected == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  let bytes = Array(body.utf8)
  let head =
    "POST /hook/\(event)?session=\(session)&agent=\(agent) HTTP/1.1\r\nHost: tr\r\nX-TR-Token: \(token.trimmingCharacters(in: .whitespacesAndNewlines))\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\n\r\n"
  let all = Array(head.utf8) + bytes
  _ = all.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  var received = Data()
  let deadline = Date().addingTimeInterval(5)
  while Date() < deadline {
    var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard poll(&poller, 1, 50) > 0 else { continue }
    var chunk = [UInt8](repeating: 0, count: 4096)
    let n = read(fd, &chunk, chunk.count)
    if n <= 0 { break }
    received.append(contentsOf: chunk[0..<n])
  }
  let text = String(decoding: received, as: UTF8.self)
  let line = text.split(separator: "\r\n").first ?? ""
  return Int(line.split(separator: " ").dropFirst().first ?? "") ?? 0
}

private func ddSpawn(_ client: Client, _ id: String, _ script: String, cols: Int = 40, rows: Int = 8) throws {
  try client.request(spawn(id, script, cols: cols, rows: rows))
  guard try client.event({ if case .spawned = $0 { true } else { false } }) != nil else {
    throw POSIXError(.EIO)
  }
}

/// A one-connection Unix socket listener (Claude's inbox): every byte it receives is kept.
private final class DDInboxListener {
  let path: String
  private let received = Mutex(Data())
  private var fd: Int32 = -1

  init() throws {
    path = "/private/tmp/wavi-ddi-\(getpid())-\(UInt32.random(in: 0..<UInt32.max)).sock"
    unlink(path)
    fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (i, byte) in Array(path.utf8).enumerated() { raw[i] = byte }
    }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, listen(fd, 2) == 0 else {
      close(fd)
      throw POSIXError(.EIO)
    }
    let listenFD = fd
    DispatchQueue.global().async { [weak self] in
      let client = accept(listenFD, nil, nil)
      guard client >= 0 else { return }
      defer { close(client) }
      var chunk = [UInt8](repeating: 0, count: 4096)
      while true {
        let n = read(client, &chunk, chunk.count)
        if n <= 0 { break }
        guard let self else { break }
        self.received.withLock { $0.append(contentsOf: chunk[0..<n]) }
      }
    }
  }

  deinit {
    if fd >= 0 {
      close(fd)
      unlink(path)
    }
  }

  var text: String {
    received.withLock { String(decoding: $0, as: UTF8.self) }
  }
}

@Test func childStopHookReachesAClaudeDispatcherInbox() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "p", kind: "claude", title: "Parent"),
        ddSession(id: "c", kind: "claude", title: "Child", dispatchedBy: "p", dispatchTask: "Task"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  let inbox = try DDInboxListener()
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try ddSpawn(client!, "p", "exec sleep 30")
  try ddSpawn(client!, "c", "exec sleep 30")
  client = nil
  usleep(200_000)
  let inboxJSON = #"{"socket":"\#(inbox.path)","token":"inbox-token"}"#
  #expect(try ddPostHook(daemon, event: "WaviInbox", session: "p", body: inboxJSON) == 200)
  #expect(
    try ddPostHook(daemon, event: "Stop", session: "c", body: #"{"last_assistant_message":"Claude inbox report."}"#)
      == 200)
  let delivered = ddWait(15) { inbox.text.contains("Claude inbox report.") }
  #expect(delivered)
  #expect(inbox.text.contains("inbox-token"))
}

// MARK: - Tests

@Test func waviLsIsAnsweredByTheDaemonWithNoApp() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "s-lead", title: "Lead"),
        ddSession(id: "s-child", title: "Child", dispatchedBy: "s-lead", dispatchTask: "Do the work"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  defer { try? FileManager.default.removeItem(atPath: ddRequestsRoot(profile)) }
  let secret = try ddSecret(profile)
  let answer = try ddRequest(profile: profile, session: "s-lead", secret: secret, command: .ls(all: false))
  #expect(answer.ok)
  #expect(answer.text.contains("id s-child"))
  #expect(answer.text.contains("Child"))
}

@Test func waviRunAndAppOnlyCommandsAnswerTheyNeedTheApp() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile, sessions: [ddSession(id: "s-lead", title: "Lead")],
      leaders: ["p1": "s-lead"])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  defer { try? FileManager.default.removeItem(atPath: ddRequestsRoot(profile)) }
  let secret = try ddSecret(profile)
  let run = try ddRequest(
    profile: profile, session: "s-lead", secret: secret,
    command: .run(agent: .claude, task: "Fix it", title: nil, model: nil, base: .head, ui: nil, card: nil))
  #expect(!run.ok)
  #expect(run.failure == WaviFailure.notAllowed.rawValue)
  #expect(
    run.text
      == "Wavi is closed: starting a session needs the Wavi app open. Ask the user to open Wavi, then run it again.")
  let adopt = try ddRequest(profile: profile, session: "s-lead", secret: secret, command: .adopt(id: "s-x", task: "T"))
  #expect(adopt.failure == WaviFailure.notAllowed.rawValue && adopt.text == run.text)

  let task = try ddRequest(profile: profile, session: "s-lead", secret: secret, command: .taskLs(all: false))
  #expect(task.failure == WaviFailure.notAllowed.rawValue)
  #expect(task.text.contains("needs the Wavi app open"))
  let browser = try ddRequest(profile: profile, session: "s-lead", secret: secret, command: .browser(.reload))
  #expect(browser.failure == WaviFailure.notAllowed.rawValue)
  #expect(browser.text.contains("needs the Wavi app open"))
  let schedule = try ddRequest(profile: profile, session: "s-lead", secret: secret, command: .schedules)
  #expect(schedule.failure == WaviFailure.notAllowed.rawValue)
  #expect(schedule.text.contains("needs the Wavi app open"))
  try? daemon.process.terminate()
}

@Test func childStopHookMakesTheDaemonDeliverAReportToItsDispatcher() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "p", kind: "gemini", title: "Parent"),
        ddSession(id: "c", kind: "claude", title: "Child", dispatchedBy: "p", dispatchTask: "Task"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  let received = profile + "/received.txt"
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try ddSpawn(client!, "p", "exec cat > '\(received)'")
  try ddSpawn(client!, "c", "exec sleep 30")
  client = nil
  usleep(200_000)
  let status = try ddPostHook(
    daemon, event: "Stop", session: "c", body: #"{"last_assistant_message":"All done on the child."}"#)
  #expect(status == 200)
  let delivered = ddWait(15) {
    guard let text = try? String(contentsOfFile: received, encoding: .utf8) else { return false }
    return text.contains("All done on the child.")
  }
  #expect(delivered)
}

@Test func appHelloStopsHostingAndWritesDaemonState() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile, sessions: [ddSession(id: "s-lead", title: "Lead")], leaders: ["p1": "s-lead"])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  defer { try? FileManager.default.removeItem(atPath: ddRequestsRoot(profile)) }
  let secret = try ddSecret(profile)
  let told = try ddRequest(
    profile: profile, session: "s-lead", secret: secret, command: .tell(text: "Decide the login question"))
  #expect(told.ok)
  let client = try daemon.connect()
  _ = try welcome(client)
  let path = profile + "/dispatch/daemon-state.json"
  #expect(FileManager.default.fileExists(atPath: path))
  let raw = OrderedJSON.parse((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
  #expect(raw?["confirms"]?.array != nil)
  #expect(raw?["tells"]?["s-lead"]?.string == "Decide the login question")

  // The daemon stopped hosting: its request server no longer takes new requests.
  let root = ddRequestsRoot(profile)
  let dir = root + "/s-lead"
  let id = "abcd1234abcd1234"
  try FileManager.default.createDirectory(atPath: dir + "/req", withIntermediateDirectories: true)
  try FileManager.default.createDirectory(atPath: dir + "/res", withIntermediateDirectories: true)
  let token = Dispatch.waviToken(secret: secret, sessionId: "s-lead")
  try Data("{\"token\":\"\(token)\",\"command\":\(WaviCommand.ls(all: false).json.stringify())}".utf8)
    .write(to: URL(fileURLWithPath: dir + "/req/" + id + ".json"))
  usleep(700_000)
  #expect(!FileManager.default.fileExists(atPath: dir + "/res/" + id + ".json"))

  // Puts the client out of scope before the daemon's deinit.
  withExtendedLifetime(client) {}
}

@Test func reportQueueKeepsTheIdleDaemonUp() throws {
  var profile = ""
  let daemon = try RunningDaemon(environment: ["TR_PTYD_IDLE_MS": "300"]) { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "p", kind: "gemini", title: "Parent"),
        ddSession(id: "c", kind: "claude", title: "Child", dispatchedBy: "p", dispatchTask: "Task"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try ddSpawn(client!, "p", "exec sleep 30")
  try ddSpawn(client!, "c", "sleep 0.5; exit 0")
  client = nil
  usleep(150_000)
  let status = try ddPostHook(
    daemon, event: "Stop", session: "c", body: #"{"last_assistant_message":"Child finished."}"#)
  #expect(status == 200)
  // The child ends 0.5 s after its spawn; the 300 ms idle timer would exit the daemon while the report (3 s debounce)
  // still waits, unless the queue keeps it up.
  usleep(1_700_000)
  #expect(daemon.process.isRunning)
}

// MARK: - Review round 1

@Test func daemonRestoresWorkspaceSavedAfterDaemonStartWhenAppCloses() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [ddSession(id: "s-lead", title: "Lead")],
      dispatch: ddHeldText("state written before the daemon started"))
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  defer { try? FileManager.default.removeItem(atPath: ddRequestsRoot(profile)) }
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  // The app resolved its old state and saved a different one while attached.
  usleep(80_000)
  let newer = ddWorkspaceJSON(
    projectRoot: profile,
    sessions: [ddSession(id: "s-lead", title: "Lead")],
    dispatch: ddHeldText("state saved while the app ran"))
  try newer.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  client = nil
  usleep(250_000)

  let app = try daemon.connect()
  _ = try welcome(app)
  let state = try #require(ddDaemonState(profile))
  let held = try #require(state["held"]?["s-lead"]?.array)
  #expect(held.contains { $0["text"]?.string == "state saved while the app ran" })
  #expect(!held.contains { $0["text"]?.string == "state written before the daemon started" })
  withExtendedLifetime(app) {}
}

@Test func piMessagesSurviveTheAppHandOff() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "p", title: "Parent"),
        ddSession(id: "c", kind: "pi", title: "Pi child", dispatchedBy: "p", dispatchTask: "Task"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  defer { try? FileManager.default.removeItem(atPath: ddRequestsRoot(profile)) }
  let secret = try ddSecret(profile)
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try ddSpawn(client!, "p", "exec sleep 30")
  try ddSpawn(client!, "c", "exec sleep 30")
  client = nil
  usleep(200_000)
  // The Pi extension polls right before the message is delivered, so its inbox accepts it.
  #expect(try ddPostHook(daemon, event: "WaviMessages", session: "c", agent: "pi") == 200)
  let sent = try ddRequest(profile: profile, session: "p", secret: secret, command: .send(id: "c", text: "pi hello"))
  #expect(sent.ok)
  #expect(sent.text.contains("It is in."))

  let app = try daemon.connect()
  _ = try welcome(app)
  let state = try #require(ddDaemonState(profile))
  let queued = try #require(state["piMessages"]?["c"]?.array)
  #expect(queued.contains { $0.string?.contains("pi hello") == true })

  let inbox = PiInbox()
  inbox.restore("c", queued.compactMap(\.string))
  #expect(inbox.take("c").contains { $0.contains("pi hello") })
  withExtendedLifetime(app) {}
}

@Test @MainActor func journalKeepsAChildsStopAndTheAppReplayQueuesNoSecondReport() async throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "p", title: "Parent"),
        ddSession(id: "c", title: "Child", dispatchedBy: "p", dispatchTask: "Task"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try ddSpawn(client!, "p", "exec sleep 30")
  try ddSpawn(client!, "c", "exec sleep 30")
  client = nil
  usleep(200_000)
  #expect(
    try ddPostHook(daemon, event: "Stop", session: "c", body: #"{"last_assistant_message":"Child finished."}"#) == 200)
  usleep(200_000)
  let app = try daemon.connect()
  _ = try welcome(app)
  let snapshot = try #require(try attached(app, "c"))
  #expect(snapshot.hooks?.contains { $0.event == "Stop" } == true)
  let state = try #require(ddDaemonState(profile))
  #expect(state["hookAt"]?["c"]?.number ?? 0 > 1_700_000_000_000)

  // The app merges the daemon's state and replays the same Stop: the daemon's report is the only one.
  let workspace = """
    {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/tmp/acme"}],\
    "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/tmp/acme","isMain":true}],\
    "sessions":[{"id":"p","worktreeId":"w1","kind":"claude","title":"Parent","startedAt":1,"lastActivityAt":2},\
    {"id":"c","worktreeId":"w1","kind":"claude","title":"Child","startedAt":1,"lastActivityAt":2,"dispatchedBy":"p"}]}
    """
  let daemonEngine = DDHarness(workspace)
  daemonEngine.status.states["c"] = SessionState(
    kind: .agent(.claude), now: 1_000, options: .init(status: .running, phase: .ready))
  let before = try #require(daemonEngine.status.states["c"])
  let after = SessionStateMachine.reduce(
    before, .event(.stop(message: "Child finished.", workflows: nil)), now: 2_000, lang: .en)
  _ = daemonEngine.engine.changed("c", before, after, .event(.stop(message: "Child finished.", workflows: nil)))
  #expect(await daemonEngine.waitUntil { daemonEngine.deliverer.channelCalls.count == 1 })
  daemonEngine.engine.recordDaemonHook("c", at: 2_000)
  let daemonState = daemonEngine.engine.daemonState()
  #expect(daemonState.hookAt["c"] == 2_000)

  let appEngine = DDHarness(workspace)
  appEngine.status.states["c"] = SessionState(
    kind: .agent(.claude), now: 1_000, options: .init(status: .running, phase: .ready))
  appEngine.engine.mergeDaemonState(daemonState)
  let replayBefore = try #require(appEngine.status.states["c"])
  let replayAfter = SessionStateMachine.reduce(
    replayBefore, .event(.stop(message: "Child finished.", workflows: nil)), now: 4_000, lang: .en)
  _ = appEngine.engine.changed(
    "c", replayBefore, replayAfter, .event(.stop(message: "Child finished.", workflows: nil)), at: 2_000,
    replayed: true)
  try? await Task.sleep(for: .milliseconds(80))
  #expect(appEngine.deliverer.channelCalls.isEmpty)
  #expect(appEngine.engine.reportQueue("p").pending.isEmpty)
  withExtendedLifetime(app) {}
}

@Test @MainActor func theAppsReattachSignalKeepsTheReplayBound() async throws {
  let workspace = """
    {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/tmp/acme"}],\
    "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/tmp/acme","isMain":true}],\
    "sessions":[{"id":"p","worktreeId":"w1","kind":"claude","title":"Parent","startedAt":1,"lastActivityAt":2},\
    {"id":"c","worktreeId":"w1","kind":"claude","title":"Child","startedAt":1,"lastActivityAt":2,"dispatchedBy":"p"}]}
    """
  let h = DDHarness(workspace)
  h.engine.mergeDaemonState(DaemonDispatchState(saved: nil, hookAt: ["c": 2_000]))
  let running = SessionState(kind: .agent(.claude), now: 1_000, options: .init(status: .running, phase: .ready))
  // The app's .reattached comes before the journal replay (no saved status for the child): it must keep the bound.
  let reattached = SessionStateMachine.reduce(running, .reattached(exited: false), now: 3_000, lang: .en)
  h.engine.changed("c", running, reattached, .reattached(exited: false), at: nil, replayed: false)
  let stopped = SessionStateMachine.reduce(
    reattached, .event(.stop(message: "Child finished.", workflows: nil)), now: 3_100, lang: .en)
  h.engine.changed(
    "c", reattached, stopped, .event(.stop(message: "Child finished.", workflows: nil)), at: 2_000, replayed: true)
  try? await Task.sleep(for: .milliseconds(80))
  #expect(h.deliverer.channelCalls.isEmpty)
  #expect(h.engine.reportQueue("p").pending.isEmpty)
}

@Test @MainActor func appReportsTheNextRealTurnAfterADaemonHandledStop() async throws {
  let workspace = """
    {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/tmp/acme"}],\
    "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/tmp/acme","isMain":true}],\
    "sessions":[{"id":"p","worktreeId":"w1","kind":"claude","title":"Parent","startedAt":1,"lastActivityAt":2},\
    {"id":"c","worktreeId":"w1","kind":"claude","title":"Child","startedAt":1,"lastActivityAt":2,"dispatchedBy":"p"}]}
    """
  let h = DDHarness(workspace)
  h.engine.mergeDaemonState(DaemonDispatchState(saved: nil, hookAt: ["c": 2_000]))
  // Restored from the daemon-written session-status: the handled Stop is already reflected, nothing is replayed.
  let restored = SessionState(
    kind: .agent(.claude), now: 2_000,
    options: .init(status: .doneUnread, phase: .ready, finishedAt: 2_000))
  h.status.states["c"] = restored
  let prompt = SessionStateMachine.reduce(
    restored, .event(.promptSubmit(prompt: "next turn")), now: 3_000, lang: .en)
  h.status.states["c"] = prompt
  h.engine.changed("c", restored, prompt, .event(.promptSubmit(prompt: "next turn")), at: 3_000, replayed: false)
  let stop = SessionStateMachine.reduce(
    prompt, .event(.stop(message: "Next turn done.", workflows: nil)), now: 4_000, lang: .en)
  h.status.states["c"] = stop
  h.engine.changed(
    "c", prompt, stop, .event(.stop(message: "Next turn done.", workflows: nil)), at: 4_000, replayed: false)
  #expect(await h.waitUntil { h.deliverer.channelCalls.count == 1 })
  #expect(h.deliverer.channelCalls.first?["text"]?.string?.contains("Next turn done.") == true)
}

@Test func piMessagesAreFilteredAndRestoredAhead() {
  let raw = OrderedJSON.parse(#"{"piMessages":{"live":["from daemon"],"gone":["x"]}}"#)!
  let state = DaemonDispatchState.parse(raw, sessions: ["live"])
  #expect(state?.piMessages == ["live": ["from daemon"]])
  let inbox = PiInbox()
  inbox.restore("live", ["already queued"])
  inbox.restore("live", state?.piMessages["live"] ?? [])
  #expect(inbox.take("live") == ["from daemon", "already queued"])
}

@Test func daemonDeliversOverAPlaceholderWhenTheCursorIsAtTheStart() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "p", kind: "gemini", title: "Parent"),
        ddSession(id: "c", kind: "claude", title: "Child", dispatchedBy: "p", dispatchTask: "Task"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  let received = profile + "/received.txt"
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try ddSpawn(
    client!, "p",
    "printf '❯ Try \"fix the bug\"'; printf '\\033[1;3H'; cat > '\(received)'", cols: 80, rows: 24)
  try ddSpawn(client!, "c", "exec sleep 30")
  client = nil
  usleep(200_000)
  #expect(
    try ddPostHook(daemon, event: "Stop", session: "c", body: #"{"last_assistant_message":"Placeholder delivered."}"#)
      == 200)
  let delivered = ddWait(10) {
    ((try? String(contentsOfFile: received, encoding: .utf8)) ?? "").contains("Placeholder delivered")
  }
  #expect(delivered)
}

@Test @MainActor func aDraftForSixtySecondsMovesTheReportToHeld() async throws {
  let workspace = """
    {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/tmp/acme"}],\
    "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/tmp/acme","isMain":true}],\
    "sessions":[{"id":"p","worktreeId":"w1","kind":"gemini","title":"Parent","startedAt":1,"lastActivityAt":2},\
    {"id":"c","worktreeId":"w1","kind":"claude","title":"Child","startedAt":1,"lastActivityAt":2,"dispatchedBy":"p"}]}
    """
  let h = DDHarness(workspace)
  h.deliverer.draft = true
  h.deliverer.retryDraft = true
  h.status.states["p"] = SessionState(
    kind: .agent(.gemini), now: 1_000, options: .init(status: .idle, phase: .ready))
  h.status.states["c"] = SessionState(
    kind: .agent(.claude), now: 1_000, options: .init(status: .running, phase: .ready))
  let before = try #require(h.status.states["c"])
  let after = SessionStateMachine.reduce(
    before, .event(.stop(message: "Child finished.", workflows: nil)), now: 2_000, lang: .en)
  h.status.states["c"] = after
  _ = h.engine.changed("c", before, after, .event(.stop(message: "Child finished.", workflows: nil)))
  #expect(await h.waitUntil { h.engine.held["p"]?.isEmpty == false })
  #expect(h.engine.reportQueue("p").pending.isEmpty)
  #expect(h.engine.hasPendingHeld)
  if case .report(let report)? = h.engine.held["p"]?.first {
    #expect(report.message == "Child finished.")
  } else {
    Issue.record("expected a held report, got \(String(describing: h.engine.held["p"]))")
  }
}

@Test func daemonDoesNotTypeAReportOverAUsersDraft() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "p", kind: "gemini", title: "Parent"),
        ddSession(id: "c", kind: "claude", title: "Child", dispatchedBy: "p", dispatchTask: "Task"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  let received = profile + "/received.txt"
  let clear = profile + "/clear-draft"
  let cleared = profile + "/cleared"
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try ddSpawn(
    client!, "p",
    "printf '❯ I was typing this'; while [ ! -f '\(clear)' ]; do sleep 0.1; done; "
      + "printf '\\033[2J\\033[H❯ '; touch '\(cleared)'; cat > '\(received)'", cols: 80, rows: 24)
  try ddSpawn(client!, "c", "exec sleep 30")
  client = nil
  usleep(200_000)
  #expect(
    try ddPostHook(daemon, event: "Stop", session: "c", body: #"{"last_assistant_message":"Child finished."}"#) == 200)
  let queued = ddWait(8) {
    guard let state = ddDaemonState(profile),
      let pending = state["queues"]?["p"]?["pending"]?.array
    else { return false }
    return pending.contains { $0["childId"]?.string == "c" && $0["message"]?.string == "Child finished." }
      && state["held"]?["p"] == nil
  }
  #expect(queued)
  // Past the 3 s debounce the draft still stops the typing: the report stays queued, nothing reached the terminal.
  usleep(3_500_000)
  #expect(!((try? String(contentsOfFile: received, encoding: .utf8)) ?? "").contains("Child finished"))
  let state = try #require(ddDaemonState(profile))
  #expect(state["queues"]?["p"]?["pending"]?.array?.isEmpty == false)
  #expect(state["held"]?["p"] == nil)

  // Once the line is empty, the queued report goes in.
  try Data().write(to: URL(fileURLWithPath: clear))
  #expect(ddWait(3) { FileManager.default.fileExists(atPath: cleared) })
  let delivered = ddWait(8) {
    ((try? String(contentsOfFile: received, encoding: .utf8)) ?? "").contains("Child finished")
  }
  #expect(delivered)

  #expect(daemonInputLineIsDraft(rows: ["❯ hello"], cursor: (x: 7, y: 0)))
  #expect(!daemonInputLineIsDraft(rows: ["❯ "], cursor: (x: 2, y: 0)))
  #expect(!daemonInputLineIsDraft(rows: [#"❯ Try "fix the bug""#], cursor: (x: 2, y: 0)))
  #expect(!daemonInputLineIsDraft(rows: ["› Ask Codex to do anything"], cursor: (x: 2, y: 0)))
  #expect(!daemonInputLineIsDraft(rows: ["│ > "], cursor: (x: 4, y: 0)))
  #expect(daemonInputLineIsDraft(rows: ["│ > hello"], cursor: (x: 9, y: 0)))
  #expect(!daemonInputLineIsDraft(rows: ["reply", "❯ ", "  ? for shortcuts"], cursor: (x: 2, y: 1)))
  // A draft of several lines, the cursor on a continuation line.
  #expect(daemonInputLineIsDraft(rows: ["❯ first line", "  second"], cursor: (x: 8, y: 1)))
  #expect(daemonInputLineIsDraft(rows: ["╭────╮", "│ > a │", "│   b │", "╰────╯"], cursor: (x: 5, y: 2)))
  // A rule between the prompt and the cursor: not the input.
  #expect(!daemonInputLineIsDraft(rows: ["❯ old", "────", "  ? for shortcuts"], cursor: (x: 2, y: 2)))
}

// MARK: - Minimal engine harness for the app-replay check

@MainActor
private final class DDClock: DispatchClock {
  var current: Double = 1_000
  var now: Double { current }
  func sleep(milliseconds: Int) async {
    current += Double(milliseconds)
    await Task.yield()
  }
}

@MainActor
private final class DDDirectory: DispatchDirectory {
  let file: WorkspaceFile?
  var saved: SavedDispatch?
  init(_ json: String) { file = WorkspaceFile.sanitize(OrderedJSON.parse(json), now: 1_000) }
  func session(_ id: String) -> PersistedSession? { file?.sessions.first { $0.id == id } }
  func worktree(of id: String) -> PersistedWorktree? {
    session(id).flatMap { session in file?.worktrees.first { $0.id == session.worktreeId } }
  }
  func sessions() -> [PersistedSession] { file?.sessions ?? [] }
  func projects() -> [Project] { file?.projects ?? [] }
  func worktrees() -> [PersistedWorktree] { file?.worktrees ?? [] }
  func leader(of project: String) -> String? { file?.leaderSessions[project] }
  func adoptSession(_ child: String, under parent: String, task: String) {}
  func savedDispatch() -> SavedDispatch? { saved }
  func saveDispatch(_ saved: SavedDispatch?) { self.saved = saved }
}

@MainActor
private final class DDStatus: DispatchStatusSource {
  var states: [String: SessionState] = [:]
  var reopened: [String] = []
  func state(_ id: String) -> SessionState? { states[id] }
  func reopenFinish(_ id: String) { reopened.append(id) }
}

@MainActor
private final class DDStarter: DispatchStarter {
  let gitRunner = GitRunner(lang: .en)
  func installedAgents() -> Set<CliAgent> { [.claude] }
  func isInstalled(_ binary: String) -> Bool { false }
  func newSessionInfo(root: String) async -> NewSessionInfo? { nil }
  func hasUncommitted(_ path: String) async -> Bool { false }
  func addChild(_ child: DispatchChildStart, failed: @escaping @MainActor () async -> Void) -> Bool { false }
}

@MainActor
private final class DDDeliverer: DispatchDeliverer {
  var channelResult: DeliverResult = .delivered
  var channelCalls: [OrderedJSON] = []
  var draft = false
  var retryDraft = false
  func typing(in session: String) -> (lastKeyAt: Double?, draft: Bool) { (nil, draft) }
  var retriesDraft: Bool { retryDraft }
  func lastSubmitIn(_ session: String) -> Double? { nil }
  func submit(_ session: String, _ text: String, user: Bool) async -> String? { nil }
  func interrupt(_ session: String, gui: Bool) async {}
  func guiDeliver(_ session: String, _ text: String) async -> Bool? { nil }
  func channelDeliver(_ raw: OrderedJSON) async -> DeliverResult {
    channelCalls.append(raw)
    return channelResult
  }
}

@MainActor
private final class DDApprover: DispatchApprover {
  var isFocused: Bool { false }
  func notify(title: String, body: String, tag: String) {}
  func text(_ key: DispatchUiText) -> String {
    switch key {
    case .handoffTitle(let title): return title
    case .handoffButton: return "Browser"
    case .confirmTitle(let session, let head): return "\\(session) \\(head)"
    case .confirmBody: return "Confirm"
    case .resultTitle: return "Result"
    case .fromLeader(let title): return title
    case .tellTitle(let title): return title
    }
  }
  func asksChanged() {}
}

@MainActor
private final class DDTaskBoard: DispatchTaskBoard {
  func open() async {}
  func list() async -> [TaskCard] { [] }
  func add(_ draft: TaskDraft) async -> TaskCard? { nil }
  func update(_ id: String, _ patch: TaskPatch) async -> TaskCard? { nil }
  func claim(_ id: String) -> Bool { false }
  func release(_ id: String) {}
}

@MainActor
private final class DDAppCommands: DispatchAppCommands {
  func browser(_ op: WaviBrowserOp, session: String, worktree: String, deadline: Double) async -> WaviResult {
    .ok("")
  }
  func schedule(
    _ caller: DispatchPlace, _ request: DispatchRequest, text: String, when: WaviWhen, title: String?, agent: CliAgent?
  ) async -> WaviResult { .ok("") }
  func schedules(_ caller: DispatchPlace) async -> WaviResult { .ok("") }
  func unschedule(_ caller: DispatchPlace, id: String) async -> WaviResult { .ok("") }
}

@MainActor
private struct DDHarness {
  let directory: DDDirectory
  let status = DDStatus()
  let deliverer = DDDeliverer()
  let engine: DispatchEngine

  init(_ workspace: String) {
    directory = DDDirectory(workspace)
    engine = DispatchEngine(
      directory: directory, status: status, starter: DDStarter(), deliverer: deliverer, approver: DDApprover(),
      taskBoard: DDTaskBoard(), appCommands: DDAppCommands(), clock: DDClock(), lang: { .en }, toolsOn: { true },
      autoApprove: { false })
  }

  func waitUntil(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }
}

@Test func waviDispatchStillAnswersAfterALiveUpgrade() throws {
  var profile = ""
  let daemon = try RunningDaemon { dir in
    profile = (dir as NSString).deletingLastPathComponent
    let file = ddWorkspaceJSON(
      projectRoot: profile,
      sessions: [
        ddSession(id: "s-lead", title: "Lead"), ddSession(id: "s-child", title: "Child", dispatchedBy: "s-lead"),
      ])
    try file.write(to: URL(fileURLWithPath: profile + "/workspace.json"))
  }
  defer { try? FileManager.default.removeItem(atPath: ddRequestsRoot(profile)) }
  let link = try upgradePath(to: realDaemonExecutable())
  defer { try? FileManager.default.removeItem(atPath: link.root) }
  let secret = try ddSecret(profile)
  let pid = daemon.process.processIdentifier
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.send(.upgrade(path: link.path))

  // The new daemon has no app attached, so it hosts dispatch again from the flushed state: `wavi ls` is answered.
  var answer: DDResponse?
  let deadline = Date().addingTimeInterval(10)
  while Date() < deadline {
    if let reply = try? ddRequest(
      profile: profile, session: "s-lead", secret: secret, command: .ls(all: false), timeout: 1)
    {
      answer = reply
      break
    }
    usleep(100_000)
  }
  let ls = try #require(answer)
  #expect(ls.ok)
  #expect(ls.text.contains("id s-child"))
  #expect(daemon.process.processIdentifier == pid)
  #expect(daemon.process.isRunning)

  let (next, resumed) = try reconnectAfterUpgrade(daemon)
  #expect(resumed.pid == Int(pid))
  try next.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
}
