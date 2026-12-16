// What the daemon does besides hosting PTYs (N1 unit 2), against the TS daemon's behaviour (src/pty-daemon/{index,hooks,
// idle,disk-snapshots,wake,sigterm}.ts, src/pty-host/{pipe-host,pipe-sessions}.ts): the hook socket and its journal,
// pipe sessions, the idle exit, wake, disk snapshots and SIGTERM, over the daemon's real sockets in temp dirs; and the
// pure parts directly.
import CryptoKit
import Darwin
import Foundation
import Testing
import WaviKit

@testable import WaviDaemon

// MARK: - Helpers

/// A connected, SIGPIPE-free Unix socket.
private func connectUnix(_ path: String) throws -> Int32 {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  var on: Int32 = 1
  _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &address.sun_path) { raw in
    for (i, byte) in Array(path.utf8).enumerated() { raw[i] = byte }
  }
  let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
  }
  guard connected == 0 else {
    close(fd)
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  return fd
}

private struct HTTPReply: Equatable {
  var status: Int
  var body: String
}

/// Reads what the server sends on `fd` until it closes it or `timeout` seconds pass; `closed` tells which. A
/// `100 Continue` before the final response is skipped. Blocking: call it off the main actor when the server is in this
/// process.
private func readReply(_ fd: Int32, timeout: Double) -> (reply: HTTPReply?, closed: Bool) {
  var data = Data()
  var closed = false
  let deadline = Date().addingTimeInterval(timeout)
  while deadline.timeIntervalSinceNow > 0 {
    var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard poll(&poller, 1, Int32(deadline.timeIntervalSinceNow * 1000)) > 0 else { break }
    var chunk = [UInt8](repeating: 0, count: 65536)
    let n = read(fd, &chunk, chunk.count)
    if n <= 0 {
      closed = true
      break
    }
    data.append(contentsOf: chunk[0..<n])
  }
  var text = String(decoding: data, as: UTF8.self)
  if text.hasPrefix("HTTP/1.1 100 Continue\r\n\r\n") { text.removeFirst("HTTP/1.1 100 Continue\r\n\r\n".count) }
  guard let end = text.range(of: "\r\n\r\n") else { return (nil, closed) }
  let status = text.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
  return (HTTPReply(status: status, body: String(text[end.upperBound...])), closed)
}

/// `bytes` sent to the hook socket at once.
private func sendHook(_ socketPath: String, _ bytes: String) throws -> Int32 {
  let fd = try connectUnix(socketPath)
  let all = Array(bytes.utf8)
  _ = all.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  return fd
}

/// One POST to the hook socket as tr-hook.sh sends it with curl, sent at once; `response()` reads the answer.
private final class HookPost {
  private let fd: Int32

  /// The request exactly as `raw` spells it.
  init(_ hooks: HookEndpointInfo, raw: String) throws { fd = try sendHook(hooks.socketPath, raw) }

  init(
    _ hooks: HookEndpointInfo, token: String? = nil, event: String, session: String, agent: String = "claude",
    body: String = "{}", chunked: Bool = false, expectContinue: Bool = false, contentLength: Int? = nil
  ) throws {
    fd = try connectUnix(hooks.socketPath)
    let bytes = Array(body.utf8)
    var head = "POST /hook/\(event)?session=\(session)&agent=\(agent) HTTP/1.1\r\nHost: tr\r\n"
    head += "X-TR-Token: \(token ?? hooks.token)\r\nContent-Type: application/json\r\n"
    if expectContinue { head += "Expect: 100-continue\r\n" }
    var payload: [UInt8]
    if chunked {
      head += "Transfer-Encoding: chunked\r\n\r\n"
      // Two chunks, then the last one.
      let half = bytes.count / 2
      payload = []
      for part in [Array(bytes[..<half]), Array(bytes[half...])] where !part.isEmpty {
        payload += Array("\(String(part.count, radix: 16))\r\n".utf8) + part + Array("\r\n".utf8)
      }
      payload += Array("0\r\n\r\n".utf8)
    } else {
      head += "Content-Length: \(contentLength ?? bytes.count)\r\n\r\n"
      payload = bytes
    }
    let all = Array(head.utf8) + payload
    _ = all.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  }

  deinit { close(fd) }

  /// The final response; nil if none came within `timeout` seconds.
  func response(timeout: Double = 10) -> HTTPReply? { readReply(fd, timeout: timeout).reply }
}

private func waitForExit(_ daemon: RunningDaemon, seconds: Double = 5) -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while daemon.process.isRunning, deadline.timeIntervalSinceNow > 0 { usleep(20_000) }
  return !daemon.process.isRunning
}

private func waitForFile(_ path: String, seconds: Double = 5) -> String? {
  let deadline = Date().addingTimeInterval(seconds)
  while deadline.timeIntervalSinceNow > 0 {
    if let text = try? String(contentsOfFile: path, encoding: .utf8) { return text }
    usleep(20_000)
  }
  return nil
}

private func pipeSpawn(_ id: String, _ script: String, home: String) -> HostRequest {
  .pipeSpawn(
    HostPipeSpawnRequest(
      id: id, cwd: "/tmp", agent: "claude", command: "/bin/sh", args: ["-c", script],
      baseEnv: ["PATH": "/usr/bin:/bin", "HOME": home, "SHELL": "/bin/sh"]))
}

private func isSpawned(_ event: HostEvent) -> Bool { if case .spawned = event { true } else { false } }

// MARK: - The hook socket

@Test func hookRelayAndJournal() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  let hooks = try #require(try welcome(client)?.hooks)
  // The token outlives the daemon, so already-running agents keep working with the next one.
  #expect(try String(contentsOfFile: daemon.dir + "/hook-token", encoding: .utf8) == hooks.token)
  #expect(hooks.token.wholeMatch(of: /[0-9a-f]{48}/) != nil)
  try client.request(spawn("h", "exec sleep 30"))
  _ = try client.event(isSpawned)

  #expect(try HookPost(hooks, token: "wrong", event: "Stop", session: "h").response()?.status == 403)
  #expect(try HookPost(hooks, event: "Stop1", session: "h").response()?.status == 400)
  #expect(try HookPost(hooks, event: "Stop", session: "h", agent: "opencode").response()?.status == 400)
  #expect(try HookPost(hooks, event: "Stop", session: "nobody").response()?.status == 404)
  #expect(try HookPost(hooks, event: "Stop", session: "h", contentLength: 40 << 20).response()?.status == 413)

  // Attached: relayed to the app, whose answer is the response; the tool's output is clipped on the way.
  let long = String(repeating: "x", count: 50_000)
  let post = try HookPost(
    hooks, event: "PermissionRequest", session: "h",
    body: #"{"tool_name":"Bash","tool_response":"\#(long)","n":1}"#, expectContinue: true)
  let relayed = try client.next { if case .hook = $0 { true } else { false } }
  guard case .hook(let rid, "h", "PermissionRequest", "claude", let payload) = relayed else {
    Issue.record("\(String(describing: relayed))")
    return
  }
  #expect(payload["n"] == .number(1))
  #expect(payload["tool_response"]?.string == clipText(long, head: 2_000, tail: 16_000))
  try client.send(.hookReply(rid: rid, status: 200, body: #"{"behavior":"allow"}"#))
  #expect(post.response() == HTTPReply(status: 200, body: #"{"behavior":"allow"}"#))

  let unknown = try HookPost(hooks, event: "Stop", session: "h", chunked: true)
  guard case .hook(let second, _, _, _, _) = try client.next({ if case .hook = $0 { true } else { false } }) else {
    Issue.record("no second relay")
    return
  }
  try client.send(.hookReply(rid: second, status: 404, body: ""))
  #expect(unknown.response()?.status == 404)

  // Detached: answered at once and journaled. Only the newest StatusLine is kept, a dispatch call is not.
  try client.request(.detach(id: "h"))
  for (event, body) in [
    ("Stop", #"{"a":1}"#), ("StatusLine", #"{"s":1}"#), ("WaviDispatch", "{}"), ("StatusLine", #"{"s":2}"#),
    ("WaviInbox", "{}"), ("Notification", "not json"),
  ] {
    #expect(try HookPost(hooks, event: event, session: "h", body: body).response() == HTTPReply(status: 200, body: ""))
  }
  let snapshot = try #require(try attached(client, "h"))
  #expect(snapshot.hooks?.map(\.event) == ["Stop", "StatusLine", "WaviInbox", "Notification"])
  #expect(snapshot.hooks?[1].payload == .object(["s": .number(2)]))
  #expect(snapshot.hooks?[3].payload == JSONValue.null)
  #expect(snapshot.hooks?.allSatisfy { $0.agent == "claude" && $0.at > 1.7e12 } == true)
  // Handed over once.
  #expect(try attached(client, "h")?.hooks == [])

  // A new process under the id starts with an empty journal.
  try client.request(.detach(id: "h"))
  _ = try HookPost(hooks, event: "Stop", session: "h").response()
  try client.request(spawn("h", "exec sleep 30"))
  _ = try client.event(isSpawned)
  #expect(try attached(client, "h")?.hooks == [])
}

@Test func hookSocketComesBackWhenItsFileIsGone() throws {
  let daemon = try RunningDaemon(environment: ["TR_HOOKS_CHECK_MS": "200"])
  let client = try daemon.connect()
  let hooks = try #require(try welcome(client)?.hooks)
  unlink(hooks.socketPath)
  var back = false
  for _ in 0..<100 where !back {
    usleep(50_000)
    back = FileManager.default.fileExists(atPath: hooks.socketPath)
  }
  #expect(back)
  #expect(try HookPost(hooks, event: "Stop", session: "nobody").response()?.status == 404)
}

/// A POST head for `/hook/Stop` of `session` with `headers`, up to the blank line.
private func hookHead(_ hooks: HookEndpointInfo, session: String = "nobody", _ headers: [String]) -> String {
  (["POST /hook/Stop?session=\(session)&agent=claude HTTP/1.1", "Host: tr", "X-TR-Token: \(hooks.token)"] + headers)
    .map { $0 + "\r\n" }.joined() + "\r\n"
}

@Test func hostileHookRequestsGetAnErrorAndTheDaemonLives() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  let hooks = try #require(try welcome(client)?.hooks)
  func status(_ raw: String) throws -> Int? { try HookPost(hooks, raw: raw).response()?.status }

  // Content-Length: a non-negative decimal, the same in every copy, never with chunked.
  #expect(try status(hookHead(hooks, ["Content-Length: -1"]) + "{}") == 400)
  #expect(try status(hookHead(hooks, ["Content-Length: abc"]) + "{}") == 400)
  #expect(try status(hookHead(hooks, ["Content-Length: +2"]) + "{}") == 400)
  #expect(try status(hookHead(hooks, ["Content-Length: 99999999999999999999999"]) + "{}") == 400)
  #expect(try status(hookHead(hooks, ["Content-Length: 2", "Content-Length: 3"]) + "{}") == 400)
  #expect(try status(hookHead(hooks, ["Content-Length: 2", "Transfer-Encoding: chunked"]) + "{}") == 400)
  // Chunk sizes: one that would overflow, one over the limit, one that is not hex.
  let chunked = hookHead(hooks, ["Transfer-Encoding: chunked"])
  #expect(try status(chunked + "7fffffffffffffff\r\n{}") == 413)
  #expect(try status(chunked + "ffffffffffffffff\r\n{}") == 413)
  #expect(try status(chunked + "\(String(40 << 20, radix: 16))\r\n{}") == 413)
  #expect(try status(chunked + "1\r\n{\r\n2000000\r\n") == 413)
  #expect(try status(chunked + "zz\r\n{}") == 400)
  #expect(try status(chunked + "-1\r\n{}") == 400)
  // Bytes after the request are not read as anything.
  #expect(try status(hookHead(hooks, ["Content-Length: 2"]) + "{}GET / HTTP/1.1\r\n\r\n") == 404)

  #expect(daemon.process.isRunning)
  #expect(try HookPost(hooks, event: "Stop", session: "nobody").response()?.status == 404)
  try client.request(spawn("alive", "exec sleep 30"))
  #expect(try client.event(isSpawned) != nil)
}

@Test func hookDirThatIsNotOursTurnsHooksOff() throws {
  let elsewhere = FileManager.default.temporaryDirectory.appending(path: "wavi-hooks-\(UUID().uuidString.prefix(8))")
    .path
  try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: elsewhere) }
  // A symlink where the hook dir goes: the daemon must not bind its socket through it.
  let daemon = try RunningDaemon { dir in
    try FileManager.default.createSymbolicLink(atPath: hookDir(for: dir, uid: getuid()), withDestinationPath: elsewhere)
  }
  let client = try daemon.connect()
  let hello = try #require(try welcome(client))
  #expect(hello.hooks == nil)
  #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere).isEmpty)
  try client.request(spawn("alive", "exec sleep 30"))
  #expect(try client.event(isSpawned) != nil)
}

@MainActor @Test func stalledHookConnectionsTimeOutAndAreCapped() async throws {
  let dir = FileManager.default.temporaryDirectory.appending(path: "wh-\(UUID().uuidString.prefix(8))").path
  defer { try? FileManager.default.removeItem(atPath: dir) }
  // Timers far longer than a busy main thread's delays: with 300 / 600 ms, the full test run (every @MainActor test on
  // the one main thread) sometimes resumed this test after both had fired, so the third client found free slots.
  let server = try HookServer(
    socketDir: dir, token: "t", headersTimeoutMs: 2000, requestTimeoutMs: 3000, maxConnections: 2
  ) { _, respond in respond(.unknownSession) }
  defer { server.close() }
  let path = server.socketPath
  func reply(_ fd: Int32, _ seconds: Double) async -> (reply: HTTPReply?, closed: Bool) {
    await Task.detached { readReply(fd, timeout: seconds) }.value
  }

  // Nothing sent, and a head with a short body: both held until their timer, then 408 and closed.
  let silent = try connectUnix(path)
  defer { close(silent) }
  let short = try sendHook(
    path, "POST /hook/Stop?session=s&agent=claude HTTP/1.1\r\nX-TR-Token: t\r\nContent-Length: 10\r\n\r\n{}")
  defer { close(short) }
  // Both accepted (not a fixed sleep: the main thread may be late).
  for _ in 0..<400 where server.openConnections < 2 { try await Task.sleep(for: .milliseconds(5)) }
  #expect(server.openConnections == 2)
  // Over the cap: closed at once, with no answer.
  let third = try connectUnix(path)
  defer { close(third) }
  let refused = await reply(third, 2)
  #expect(refused.reply == nil && refused.closed)

  let first = await reply(silent, 5)
  #expect(first.reply?.status == 408 && first.closed)
  let second = await reply(short, 5)
  #expect(second.reply?.status == 408 && second.closed)

  // The slots are free again.
  let next = try sendHook(path, "POST /hook/Stop?session=s&agent=claude HTTP/1.1\r\nX-TR-Token: t\r\n\r\n")
  defer { close(next) }
  #expect(await reply(next, 3).reply?.status == 404)
}

@MainActor @Test func journalIsBoundedAndKeepsTheInbox() {
  let journal = HookJournal()
  journal.record("s", event: "WaviInbox", agent: "claude", payload: .null, at: 1)
  for i in 0..<100 {
    journal.record("s", event: "PostToolUse", agent: "claude", payload: .number(Double(i)), at: 1)
  }
  let entries = journal.take("s")
  #expect(entries.count == journalLimit)
  #expect(entries.first?.event == "WaviInbox")
  #expect(entries[1].payload == .number(37) && entries.last?.payload == .number(99))
  #expect(journal.take("s").isEmpty)

  // Too large to keep: the event without its body.
  journal.record(
    "big", event: "PostToolUse", agent: "codex", payload: .string(String(repeating: "x", count: 65_535)), at: 1)
  #expect(journal.take("big").first?.payload == .null)
  journal.record("fits", event: "Stop", agent: "codex", payload: .string(String(repeating: "x", count: 65_534)), at: 1)
  #expect(journal.take("fits").first?.payload != .null)

  journal.record("a", event: "Stop", agent: "claude", payload: .null, at: 1)
  journal.record("b", event: "Stop", agent: "claude", payload: .null, at: 1)
  journal.retain(["b"])
  journal.onRequest(.pipeSpawn(HostPipeSpawnRequest(id: "b", cwd: "/", command: "x", args: [])))
  #expect(journal.take("a").isEmpty && journal.take("b").isEmpty)
}

@Test func hookPayloadsAreClippedLikeTheTSOnes() throws {
  func trim(_ json: String) -> String { trimHookPayload(OrderedJSON.parse(json)!).stringify() }
  let long = String(repeating: "a", count: 30_000)
  #expect(
    trim(#"{"tool_name":"Write","tool_input":{"content":"\#(long)"},"x":1}"#)
      == #"{"tool_name":"Write","tool_input":{"content":"\#(String(repeating: "a", count: 20_000))…[30000 chars]…\#(String(repeating: "a", count: 2_000))"},"x":1}"#
  )
  // Todo tools are the session's todo list: kept whole.
  let todo = #"{"tool_name":"TodoWrite","tool_input":{"todos":"\#(long)"}}"#
  #expect(trim(todo) == todo)
  #expect(
    trim(
      #"{"tool_name":"apply_patch","tool_input":{"command":"*** Begin Patch\r\n*** Update File: a\n+x\n*** End Patch"}}"#
    )
      == #"{"tool_name":"apply_patch","tool_input":{"command":"*** Begin Patch\r\n*** Update File: a\n*** End Patch"}}"#
  )
  let items = (0..<150).map(String.init).joined(separator: ",")
  #expect(
    trim(#"{"tool_name":"Glob","tool_response":{"filenames":[\#(items)]}}"#)
      == #"{"tool_name":"Glob","tool_response":{"filenames":[\#((0..<100).map(String.init).joined(separator: ","))]}}"#
  )
  // Gemini names the call under `details`.
  #expect(
    trim(#"{"details":{"name":"x","args":{"a":"\#(long)"}}}"#)
      == #"{"details":{"name":"x","args":{"a":"\#(String(repeating: "a", count: 20_000))…[30000 chars]…\#(String(repeating: "a", count: 2_000))"}}}"#
  )
  #expect(trim("[1]") == "[1]")
  // CJK counts in UTF-16 units; just under the limit is kept.
  let cjk = String(repeating: "中", count: 2_000 + 16_000 + 32)
  #expect(trim(#"{"tool_response":"\#(cjk)"}"#) == #"{"tool_response":"\#(cjk)"}"#)
}

@Test func hookDirFallsBackToTmpWhenTooLong() {
  #expect(hookDir(for: "/short/daemon", uid: 501) == "/short/daemon/hooks")
  let long = "/" + String(repeating: "d", count: 100)
  // The first 12 hex digits of sha256(dir), as hookDirFor.
  #expect(hookDir(for: long, uid: 501).wholeMatch(of: /\/tmp\/tr-501-ptyh-[0-9a-f]{12}/) != nil)
}

// MARK: - Pipe sessions

@Test func pipeSessionStreamsLinesAndEndsWithItsStderr() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(
    pipeSpawn(
      "p", #"echo one; echo; echo '   '; printf 'two\r\n'; read x; echo "got $x"; echo oops >&2; exit 4"#,
      home: daemon.profile))
  guard case .pipeSpawned("p", let pid) = try client.event({ if case .pipeSpawned = $0 { true } else { false } }) else {
    Issue.record("not spawned")
    return
  }
  #expect(pid > 0)
  func line() throws -> HostEvent? { try client.event { if case .pipeLine = $0 { true } else { false } } }
  // Blank lines are skipped; a CR before the newline goes.
  #expect(try line() == .pipeLine(id: "p", line: "one", seq: 1))
  #expect(try line() == .pipeLine(id: "p", line: "two", seq: 2))
  try client.request(.pipeWrite(id: "p", line: "hello"))
  #expect(try line() == .pipeLine(id: "p", line: "got hello", seq: 3))
  guard case .pipeExit("p", let exit) = try client.event({ if case .pipeExit = $0 { true } else { false } }) else {
    Issue.record("no exit")
    return
  }
  #expect(exit.exitCode == 4 && exit.signal == nil && exit.stderr.hasSuffix("oops\n"))
  // Seen ending: forgotten.
  try client.request(.list)
  #expect(try client.event { if case .sessions = $0 { true } else { false } } == .sessions([]))
}

@Test func pipeSessionKeepsItsLinesForTheNextAttach() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(pipeSpawn("q", #"read a; echo "first"; read b; echo "second $b"; exit 0"#, home: daemon.profile))
  guard case .pipeSpawned(_, let pid) = try client.event({ if case .pipeSpawned = $0 { true } else { false } }) else {
    Issue.record("not spawned")
    return
  }
  try client.request(
    .pipeWrite(id: "q", line: #"{"type":"control_response","response":{"subtype":"success","request_id":"r1"}}"#))
  #expect(
    try client.event { if case .pipeLine = $0 { true } else { false } } == .pipeLine(id: "q", line: "first", seq: 1))
  try client.request(.detach(id: "q"))
  try client.request(.pipeWrite(id: "q", line: "x"))
  // Printed and ended while detached: nothing is sent, the session is kept with its exit.
  #expect(try client.event(timeout: 1) { if case .pipeLine = $0 { true } else { false } } == nil)
  try client.request(.list)
  #expect(
    try client.event { if case .sessions = $0 { true } else { false } }
      == .sessions([HostSessionInfo(id: "q", pid: pid, agent: "claude", exit: HostExit(exitCode: 0), pipe: true)]))

  try client.request(.pipeAttach(id: "q"))
  guard case .pipeAttached(let attached) = try client.event({ if case .pipeAttached = $0 { true } else { false } })
  else {
    Issue.record("not attached")
    return
  }
  #expect(attached.lines == ["first", "second x"] && attached.seq == 2 && !attached.truncated)
  #expect(attached.exit?.exitCode == 0 && attached.answered == ["r1"] && attached.hooks == [])
  // An ended session is shown once.
  try client.request(.pipeAttach(id: "q"))
  #expect(try client.event { if case .attachMiss = $0 { true } else { false } } == .attachMiss(id: "q"))
}

@Test func pipeSessionKilledOrRefused() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(pipeSpawn("k", "exec sleep 30", home: daemon.profile))
  _ = try client.event { if case .pipeSpawned = $0 { true } else { false } }
  // A second spawn under a live id is refused; the client attaches instead.
  try client.request(pipeSpawn("k", "exec sleep 30", home: daemon.profile))
  #expect(
    try client.event { if case .spawnError = $0 { true } else { false } }
      == .spawnError(id: "k", message: "session already exists"))
  // Killed on request: no pipe-exit follows.
  try client.request(.kill(id: "k"))
  #expect(try client.event(timeout: 1) { if case .pipeExit = $0 { true } else { false } } == nil)
  try client.request(.list)
  #expect(try client.event { if case .sessions = $0 { true } else { false } } == .sessions([]))
  // Fields of the wrong type or an empty command: a spawn-error, as `validSpawn`.
  let raw = Data(#"{"type":"pipe-spawn","id":"bad","cwd":"/tmp","command":"x","args":"no"}"#.utf8) + Data([0x0A])
  try client.sendRaw(raw)
  #expect(
    try client.event { if case .spawnError = $0 { true } else { false } }
      == .spawnError(id: "bad", message: "invalid pipe-spawn request"))
}

@Test func stdinResponsesAreReadByTheirPrefix() {
  #expect(
    answeredRequestId(#"{"type":"control_response","response":{"subtype":"success","request_id":"abc"}}"#) == "abc")
  #expect(answeredRequestId(#"{"jsonrpc":"2.0","id":7,"result":{}}"#) == "7")
  #expect(answeredRequestId(#"{"id":"x\"y","error":{}}"#) == "x\"y")
  #expect(answeredRequestId(#"{"type":"extension_ui_response","id":"u1","value":1}"#) == "u1")
  #expect(answeredRequestId(#"{"id":12345678901234567890,"result":1}"#) == "12345678901234567000")
  #expect(answeredRequestId(#"{"jsonrpc":"2.0","method":"x","id":1}"#) == nil)
  #expect(answeredRequestId(#" {"id":1,"result":1}"#) == nil)
}

// MARK: - Idle exit, wake

@Test func exitsWhenNobodyConnects() throws {
  let daemon = try RunningDaemon(environment: ["TR_PTYD_IDLE_MS": "300"])
  #expect(waitForExit(daemon, seconds: 5))
  #expect(daemon.process.terminationStatus == 0)
  #expect(!FileManager.default.fileExists(atPath: daemon.dir + "/daemon.json"))
}

@Test func exitsOnceNoAppAndNoProcessAreLeft() throws {
  let daemon = try RunningDaemon(environment: ["TR_PTYD_IDLE_MS": "300"])
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try client!.request(spawn("s", "read x; exit 0"))
  _ = try client!.event(isSpawned)
  client = nil
  // A running process keeps it.
  usleep(900_000)
  #expect(daemon.process.isRunning)
  client = try daemon.connect()
  _ = try welcome(client!)
  try client!.request(.write(id: "s", data: "\r"))
  _ = try client!.event { if case .exit = $0 { true } else { false } }
  // So does a connected app.
  usleep(900_000)
  #expect(daemon.process.isRunning)
  client = nil
  #expect(waitForExit(daemon))
}

@Test func aPendingWakeKeepsTheDaemonUp() throws {
  let daemon = try RunningDaemon(environment: ["TR_PTYD_IDLE_MS": "300"])
  let app = daemon.profile + "/Fake.app"
  try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  // Due in an hour: never reached by this test, so nothing is opened.
  try client!.send(.wake(at: epochMs() + 3_600_000, app: app))
  client = nil
  usleep(1_000_000)
  #expect(daemon.process.isRunning)

  client = try daemon.connect()
  _ = try welcome(client!)
  // An app that is not there is no wake.
  try client!.send(.wake(at: epochMs() + 3_600_000, app: daemon.profile + "/Missing.app"))
  client = nil
  #expect(waitForExit(daemon))
}

@MainActor @Test func wakeOpensTheAppWhenDueAndNoAppIsConnected() async throws {
  let app = FileManager.default.temporaryDirectory.appending(path: "wavi-wake-\(UUID().uuidString.prefix(8)).app").path
  try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: app) }
  var now = 1_000.0
  var connected = false
  var opened: [String] = []
  var changes = 0
  let timer = WakeTimer(
    now: { now }, appConnected: { connected }, open: { opened.append($0) }, changed: { changes += 1 })
  timer.set(WakeRequest(at: 1_200, app: app))
  #expect(timer.pending && changes == 1)
  // Due 200 ms from `now`; the clock is moved, as a sleep would.
  now = 1_300
  try await Task.sleep(for: .milliseconds(400))
  #expect(opened == [app] && !timer.pending && changes == 2)

  connected = true
  timer.set(WakeRequest(at: 1_300, app: app))
  try await Task.sleep(for: .milliseconds(200))
  #expect(opened == [app] && !timer.pending)

  // `open` is reaped once it exits: no zombie is left (kill(pid, 0) succeeds on a zombie).
  let pid = try spawnReaped("/usr/bin/true", [])
  var gone = false
  for _ in 0..<100 where !gone {
    try await Task.sleep(for: .milliseconds(20))
    gone = kill(pid, 0) == -1 && errno == ESRCH
  }
  #expect(gone)

  #expect(parseWake(at: 5, app: "/A.app", now: 0) == WakeRequest(at: 5, app: "/A.app"))
  #expect(parseWake(at: 5, app: "A.app", now: 0) == nil)
  #expect(parseWake(at: 5, app: "/A", now: 0) == nil)
  #expect(parseWake(at: .infinity, app: "/A.app", now: 0) == nil)
  #expect(parseWake(at: 401 * 86_400_000, app: "/A.app", now: 0) == nil)
  #expect(parseWake(at: nil, app: "/A.app", now: 0) == nil)
}

// MARK: - Disk snapshots, SIGTERM

/// A session that answers one line, detached before it does: its output arrives while nobody is attached.
private func detachedSessionPrinted(_ client: Client, _ id: String) throws {
  try client.request(spawn(id, #"read x; echo "typed $x"; exec sleep 30"#))
  _ = try client.event(isSpawned)
  try client.request(.detach(id: id))
  try client.request(.write(id: id, data: "late\r"))
}

@Test func detachedScreenGoesToDiskOnceQuiet() throws {
  let daemon = try RunningDaemon(environment: ["TR_PTYD_SNAPSHOT_QUIET_MS": "200"])
  let client = try daemon.connect()
  _ = try welcome(client)
  try detachedSessionPrinted(client, "snap")
  let text = try #require(waitForFile(daemon.profile + "/terminal-snapshots/snap.json"))
  #expect(text.hasPrefix(#"{"cols":40,"rows":8,"data":""#))
  let file = try #require(OrderedJSON.parse(text))
  #expect(file["data"]?.string?.contains("typed late") == true)
}

@Test func aDetachedScreenThatNeverGoesQuietIsStillWrittenOnTime() throws {
  // A spinner or a long build: never quiet for the quiet period, written after the longest wait anyway, and again.
  let daemon = try RunningDaemon(
    environment: ["TR_PTYD_SNAPSHOT_QUIET_MS": "60000", "TR_PTYD_SNAPSHOT_MAX_WAIT_MS": "400"])
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(spawn("busy", #"read x; i=0; while :; do i=$((i+1)); echo "tick $i"; sleep 0.05; done"#))
  _ = try client.event(isSpawned)
  try client.request(.detach(id: "busy"))
  try client.request(.write(id: "busy", data: "go\r"))
  let path = daemon.profile + "/terminal-snapshots/busy.json"
  let first = try #require(waitForFile(path, seconds: 3))
  #expect(first.contains("tick"))
  usleep(1_000_000)
  #expect((try? String(contentsOfFile: path, encoding: .utf8)).map { $0 != first } == true)
}

@Test func pendingScreensAreWrittenOnShutdown() throws {
  let daemon = try RunningDaemon(environment: ["TR_PTYD_SNAPSHOT_QUIET_MS": "60000"])
  let client = try daemon.connect()
  _ = try welcome(client)
  try detachedSessionPrinted(client, "flush")
  usleep(500_000)
  let path = daemon.profile + "/terminal-snapshots/flush.json"
  #expect(!FileManager.default.fileExists(atPath: path))
  try client.send(.shutdown(killSessions: true))
  #expect(waitForExit(daemon))
  #expect((try? String(contentsOfFile: path, encoding: .utf8))?.contains("typed late") == true)
}

/// A session that has printed its line while the app is attached.
private func attachedSessionPrinted(_ client: Client, _ id: String) throws {
  try client.request(spawn(id, #"echo "shown $((40+2))"; exec sleep 30"#))
  _ = try client.event(isSpawned)
  _ = try client.event { if case .data(_, let data, _) = $0 { data.contains("shown 42") } else { false } }
}

@Test func attachedScreensGoToDiskAtOnceWhenTheAppLeaves() throws {
  // The native app saves no screen itself: the daemon writes them as it goes, without the quiet period.
  let daemon = try RunningDaemon(environment: ["TR_PTYD_SNAPSHOT_QUIET_MS": "60000"])
  var client: Client? = try daemon.connect()
  _ = try welcome(client!)
  try attachedSessionPrinted(client!, "left")
  let path = daemon.profile + "/terminal-snapshots/left.json"
  #expect(!FileManager.default.fileExists(atPath: path))
  client = nil
  #expect(waitForFile(path, seconds: 2)?.contains("shown 42") == true)
  #expect(!FileManager.default.fileExists(atPath: path + ".ptyd.tmp"))
}

@Test func attachedScreensAreWrittenWhenTheAppEndsTheSessions() throws {
  // ⌥⌘Q: the screens are on disk before the sessions end, so the next launch paints them.
  let daemon = try RunningDaemon(environment: ["TR_PTYD_SNAPSHOT_QUIET_MS": "60000"])
  let client = try daemon.connect()
  _ = try welcome(client)
  try attachedSessionPrinted(client, "ended")
  try client.send(.shutdown(killSessions: true))
  #expect(waitForExit(daemon))
  let path = daemon.profile + "/terminal-snapshots/ended.json"
  #expect((try? String(contentsOfFile: path, encoding: .utf8))?.contains("shown 42") == true)
}

@Test func sigtermEndsSessionsOnlyDuringALogout() throws {
  let daemon = try RunningDaemon(environment: ["TR_PTYD_SNAPSHOT_QUIET_MS": "60000"])
  let client = try daemon.connect()
  _ = try welcome(client)
  try detachedSessionPrinted(client, "term")
  usleep(500_000)
  // Not a logout: the sessions stay, their screens go to disk in case a SIGKILL follows.
  kill(daemon.process.processIdentifier, SIGTERM)
  let path = daemon.profile + "/terminal-snapshots/term.json"
  #expect(waitForFile(path)?.contains("typed late") == true)
  #expect(daemon.process.isRunning)
  try client.request(.list)
  #expect(try client.event { if case .sessions(let s) = $0 { s.count == 1 } else { false } } != nil)

  try client.send(.systemShutdown)
  usleep(200_000)
  kill(daemon.process.processIdentifier, SIGTERM)
  #expect(waitForExit(daemon))
}

// MARK: - Timers, build id

private final class Held {}

@MainActor @Test func timersReleaseWhatTheyHoldOnceCancelledOrFired() async throws {
  // Cancelled: what the closure holds goes at once, not at the deadline (a hook request's 300 s timeout).
  weak var cancelledHeld: Held?
  do {
    let held = Held()
    cancelledHeld = held
    after(300_000) { _ = held }.cancel()
  }
  try await Task.sleep(for: .milliseconds(50))
  #expect(cancelledHeld == nil)

  // Fired, with the timer itself discarded: it still fires, then lets go.
  weak var firedHeld: Held?
  var fired = false
  do {
    let held = Held()
    firedHeld = held
    after(20) {
      _ = held
      fired = true
    }
  }
  try await Task.sleep(for: .milliseconds(300))
  #expect(fired)
  #expect(firedHeld == nil)
}

@MainActor @Test func buildIdIsTheFilesHashReadInChunks() throws {
  let path = FileManager.default.temporaryDirectory.appending(path: "wavi-build-\(UUID().uuidString.prefix(8))").path
  defer { try? FileManager.default.removeItem(atPath: path) }
  // Larger than one chunk, not a multiple of it.
  let data = Data((0..<700_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
  try data.write(to: URL(fileURLWithPath: path))
  let whole = Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(12)
  #expect(Daemon.computeBuildId(path) == String(whole))
  #expect(Daemon.computeBuildId(path + ".missing") == "unknown")
}
