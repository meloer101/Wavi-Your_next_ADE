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
  projectRoot: String, sessions: [[String: Any]], leaders: [String: String] = [:]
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
  return try! JSONSerialization.data(withJSONObject: file)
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

private func ddSpawn(_ client: Client, _ id: String, _ script: String) throws {
  try client.request(spawn(id, script))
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
