// Dispatch's app side (src/main/dispatch, PRD F21) against real folders, a real unix socket and fake executables: the
// cases of requests.test.ts, broker.test.ts, inbox-store.test.ts, deliver.test.ts and leader.test.ts, plus the
// `wavi` CLI's own protocol. Nothing here touches the user's config, daemons or the real codex.
import Foundation
import Synchronization
import Testing
import WaviKit

@testable import WaviCore

/// A fresh folder under the system temp folder, short enough for a unix socket path.
private func tempDir() -> String {
  let dir = "/tmp/wavi-t-" + String(UUID().uuidString.prefix(8))
  try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  return (dir as NSString).resolvingSymlinksInPath
}

private func mode(_ path: String) -> Int {
  ((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? Int ?? 0) & 0o777
}

/// Plays `wavi`: writes `req/<id>.json` through a temp file and a rename, as cli.ts does.
private func ask(_ dir: String, _ id: String, _ body: OrderedJSON) {
  let file = "\(dir)/req/\(id).json"
  try! Data(body.stringify().utf8).write(to: URL(fileURLWithPath: file + ".tmp"))
  rename(file + ".tmp", file)
}

private func answer(_ dir: String, _ id: String, timeout: Duration = .seconds(3)) async -> OrderedJSON? {
  let file = "\(dir)/res/\(id).json"
  let until = ContinuousClock.now + timeout
  while ContinuousClock.now < until {
    if let data = FileManager.default.contents(atPath: file) {
      return OrderedJSON.parse(String(decoding: data, as: UTF8.self))
    }
    try? await Task.sleep(for: .milliseconds(25))
  }
  return nil
}

private func json(_ text: String) -> OrderedJSON { OrderedJSON.parse(text)! }

private final class Captured<T: Sendable>: Sendable {
  let items = Mutex<[T]>([])
  func add(_ item: T) { items.withLock { $0.append(item) } }
  var all: [T] { items.withLock { $0 } }
}

@Suite struct WaviRequestServerTests {
  @Test func answersTheRightTokenAfterCheckingTheCommand() async throws {
    let root = tempDir() + "/root"
    let calls = Captured<WaviCall>()
    let server = WaviRequestServer(root: root, secret: String(repeating: "f", count: 64)) {
      calls.add($0)
      return .ok("listed")
    }
    try server.start()
    defer { server.stop() }
    let session = try #require(try server.ensureSession("s-abc"))
    #expect(session.dir == root + "/s-abc")
    #expect(mode(root) == 0o700)
    ask(
      session.dir, "aa11bb22",
      json(
        #"{"v":1,"token":"\#(session.token)","command":{"name":"ls"},"inbox":{"socket":"/tmp/cc-socks/1.sock","token":"tok"}}"#
      ))
    #expect(await answer(session.dir, "aa11bb22")?.stringify() == #"{"ok":true,"text":"listed"}"#)
    #expect(!FileManager.default.fileExists(atPath: session.dir + "/req/aa11bb22.json"))
    #expect(mode(session.dir + "/res/aa11bb22.json") == 0o600)
    #expect(
      calls.all == [
        WaviCall(
          sessionId: "s-abc", command: .ls(all: false), inbox: ClaudeInbox(socket: "/tmp/cc-socks/1.sock", token: "tok")
        )
      ])
  }

  @Test func refusesABadCommandAndStaysSilentForAWrongToken() async throws {
    let root = tempDir() + "/root"
    let asked = Captured<WaviCall>()
    let server = WaviRequestServer(root: root, secret: String(repeating: "f", count: 64)) {
      asked.add($0)
      return .ok("x")
    }
    try server.start()
    defer { server.stop() }
    let session = try #require(try server.ensureSession("s-1"))
    ask(
      session.dir, "cc33dd44",
      json(#"{"token":"\#(session.token)","command":{"name":"run","agent":"nope","task":"x"}}"#))
    #expect(await answer(session.dir, "cc33dd44")?["failure"] == .string("invalid_request"))
    let wrong = Dispatch.waviToken(secret: String(repeating: "0", count: 64), sessionId: "s-1")
    ask(session.dir, "ee55ff66", json(#"{"token":"\#(wrong)","command":{"name":"ls"}}"#))
    #expect(await answer(session.dir, "ee55ff66", timeout: .milliseconds(600)) == nil)
    // Not JSON: an answer saying so. Too large: refused unread.
    try Data("{".utf8).write(to: URL(fileURLWithPath: session.dir + "/req/0123abcd.json"))
    #expect(await answer(session.dir, "0123abcd")?["text"] == .string("The request is not JSON."))
    try Data(String(repeating: " ", count: 128 * 1024 + 1).utf8).write(
      to: URL(fileURLWithPath: session.dir + "/req/4567abcd.json"))
    #expect(await answer(session.dir, "4567abcd")?["text"] == .string("The request is too large."))
    // A name that is not `<hex>.json` is left alone.
    try Data("{}".utf8).write(to: URL(fileURLWithPath: session.dir + "/req/NOTHEX00.json"))
    try await Task.sleep(for: .milliseconds(300))
    #expect(FileManager.default.fileExists(atPath: session.dir + "/req/NOTHEX00.json"))
    #expect(asked.all.isEmpty)
  }

  @Test func sameTokenAfterARestartAndNoneForAnIdThatCannotNameAFolder() throws {
    let server = WaviRequestServer(root: tempDir() + "/root", secret: String(repeating: "f", count: 64)) { _ in
      .ok("x")
    }
    #expect(
      try server.ensureSession("s-2")?.token
        == Dispatch.waviToken(secret: String(repeating: "f", count: 64), sessionId: "s-2"))
    #expect(try server.ensureSession("..") == nil)
    #expect(try server.ensureSession(".hidden") == nil)
    #expect(try server.ensureSession("a/b") == nil)
  }

  @Test func sweepFindsRequestsWrittenBeforeTheStart() async throws {
    let root = tempDir() + "/root"
    let server = WaviRequestServer(root: root, secret: "s", sweepInterval: .milliseconds(100)) { _ in .ok("late") }
    let session = try #require(try server.ensureSession("s-3"))
    ask(session.dir, "abcdef01", json(#"{"token":"\#(session.token)","command":{"name":"schedules"}}"#))
    try server.start()
    defer { server.stop() }
    #expect(await answer(session.dir, "abcdef01")?["text"] == .string("late"))
  }
}

@Suite struct DispatchBrokerTests {
  private func setup(_ owners: [String: String], answerMs: Int = 200, store: InboxStore? = nil) -> (
    DispatchBroker<String>, Captured<(String, DispatchRequest)>
  ) {
    let sent = Captured<(String, DispatchRequest)>()
    let broker = DispatchBroker<String>(
      ownerOf: { owners[$0] }, send: { sent.add(($0, $1)) }, answerMs: answerMs, store: store)
    return (broker, sent)
  }

  @Test func relaysACallToTheOwnerAndReturnsItsAnswer() async throws {
    let (broker, sent) = setup(["s1": "win-a"])
    async let result = broker.call(WaviCall(sessionId: "s1", command: .ls(all: false)))
    while sent.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    let (owner, request) = sent.all[0]
    #expect(owner == "win-a")
    #expect(request.sessionId == "s1" && request.command == .ls(all: false) && request.callId.utf8.count == 24)
    broker.answer(owner: "win-a", callId: request.callId, raw: json(#"{"ok":true,"text":"none"}"#))
    #expect(await result == .ok("none"))
  }

  @Test func ignoresAnotherWindowAndTimesOut() async throws {
    let (broker, sent) = setup(["s1": "win-a"], answerMs: 50)
    async let result = broker.call(WaviCall(sessionId: "s1", command: .ls(all: false)))
    while sent.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    broker.answer(owner: "win-b", callId: sent.all[0].1.callId, raw: json(#"{"ok":true,"text":"not mine"}"#))
    guard case .fail(.waviUnavailable, _) = await result else {
      Issue.record("expected wavi_unavailable")
      return
    }
  }

  @Test func unavailableWithoutAWindowAndFailedForABrokenAnswer() async throws {
    let (broker, sent) = setup(["s1": "win-a"])
    guard case .fail(.waviUnavailable, _) = await broker.call(WaviCall(sessionId: "nobody", command: .schedules))
    else {
      Issue.record("expected wavi_unavailable")
      return
    }
    async let result = broker.call(WaviCall(sessionId: "s1", command: .ls(all: false)))
    while sent.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    broker.answer(owner: "win-a", callId: sent.all[0].1.callId, raw: json(#"{"ok":"yes"}"#))
    #expect(await result == .fail(.failed, "Wavi gave an answer it could not read."))
  }

  @Test func deadlineIsUnderWavisOwnWait() async throws {
    let sent = Captured<(String, DispatchRequest)>()
    let broker = DispatchBroker<String>(ownerOf: { _ in "w" }, send: { sent.add(($0, $1)) }, now: { 1_000_000 })
    async let result = broker.call(WaviCall(sessionId: "s", command: .browser(.reload)))
    while sent.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    // browserResponseMs 30 000 − slack 700 − margin 300.
    #expect(sent.all[0].1.deadline == 1_000_000 + 29_000)
    broker.answer(owner: "w", callId: sent.all[0].1.callId, result: .ok("done"))
    #expect(await result == .ok("done"))
  }

  @Test func keepsForgetsAndSavesInboxes() throws {
    let file = tempDir() + "/dispatch/inboxes.json"
    let store = InboxStore(file: file)
    let (broker, _) = setup([:], store: store)
    for id in ["live", "exited", "unlisted", "closed"] {
      broker.setInbox(id, ClaudeInbox(socket: "/tmp/\(id).sock", token: "t"))
    }
    broker.forgetInbox("closed")
    #expect(broker.inbox(of: "closed") == nil)
    broker.keepInboxes(running: ["live"])
    #expect(broker.inbox(of: "live") != nil)
    #expect(broker.inbox(of: "exited") == nil && broker.inbox(of: "unlisted") == nil)
    #expect(mode(file) == 0o600)
    #expect(
      String(decoding: FileManager.default.contents(atPath: file)!, as: UTF8.self)
        == #"{"live":{"socket":"/tmp/live.sock","token":"t"}}"#)
    // A new run reads them back; what is reported meanwhile wins.
    let (again, _) = setup([:], store: store)
    again.setInbox("other", ClaudeInbox(socket: "/tmp/o.sock", token: "u"))
    #expect(again.inbox(of: "live")?.socket == "/tmp/live.sock")
    #expect(again.inbox(of: "other")?.token == "u")
  }

  @Test func neverWritesOverAnInboxFileItCouldNotRead() throws {
    let dir = tempDir()
    let file = dir + "/inboxes.json"
    // A folder where the file should be: not readable as a file, so not written over either.
    try FileManager.default.createDirectory(atPath: file, withIntermediateDirectories: true)
    let store = InboxStore(file: file)
    #expect(store.load() == nil)
    let (broker, _) = setup([:], store: store)
    broker.setInbox("s", ClaudeInbox(socket: "/a", token: "t"))
    var isDir: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: file, isDirectory: &isDir) && isDir.boolValue)
    #expect(broker.inbox(of: "s") != nil)
  }

  @Test func loadLeavesOutWhatIsNotAnInbox() throws {
    let file = tempDir() + "/inboxes.json"
    try Data(
      #"{"ok":{"socket":"/a.sock","token":"t"},"bad id":{"socket":"/b","token":"t"},"rel":{"socket":"b","token":"t"},"x":5}"#
        .utf8
    ).write(to: URL(fileURLWithPath: file))
    #expect(InboxStore(file: file).load()?.keys == ["ok"])
    try Data("not json".utf8).write(to: URL(fileURLWithPath: file))
    #expect(InboxStore(file: file).load()?.isEmpty == true)
    #expect(InboxStore(file: file + ".missing").load()?.isEmpty == true)
  }
}

/// A unix socket server that keeps what one client sends, then closes the connection.
private final class InboxServer: @unchecked Sendable {
  let path: String
  private let fd: Int32
  let received = Mutex(Data())

  init(path: String) {
    self.path = path
    fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
    _ = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    listen(fd, 1)
    let listener = fd
    Thread.detachNewThread { [self] in
      let client = accept(listener, nil, nil)
      guard client >= 0 else { return }
      var buffer = [UInt8](repeating: 0, count: 4096)
      let n = read(client, &buffer, buffer.count)
      if n > 0 { received.withLock { $0.append(contentsOf: buffer[0..<n]) } }
      close(client)
    }
  }

  deinit {
    close(fd)
    unlink(path)
  }
}

@Suite struct DispatchDeliveryTests {
  @Test func writesTheAuthLineThenTheMessageToClaudesInbox() async throws {
    let server = InboxServer(path: tempDir() + "/in.sock")
    let ok = await DispatchDelivery.writeClaudeInbox(
      ClaudeInbox(socket: server.path, token: "tok"), text: "done: 3 files \"quoted\"")
    #expect(ok)
    #expect(
      String(decoding: server.received.withLock { $0 }, as: UTF8.self)
        == #"{"type":"auth","token":"tok"}"# + "\n"
        + #"{"type":"user","message":{"role":"user","content":"done: 3 files \"quoted\""}}"# + "\n")
  }

  /// A unix socket has no reset: a peer that closes after reading is a clean close, which deliver.ts also counts as
  /// delivered. No socket at the path is not.
  @Test func aClosedConnectionIsDeliveredAndNoSocketIsNot() async throws {
    let server = InboxServer(path: tempDir() + "/closes.sock")
    #expect(await DispatchDelivery.writeClaudeInbox(ClaudeInbox(socket: server.path, token: "t"), text: "x"))
    #expect(
      !(await DispatchDelivery.writeClaudeInbox(ClaudeInbox(socket: tempDir() + "/none.sock", token: "t"), text: "x")))
  }

  @Test func codexQueueRunsTheGivenCodexWithItsArguments() async throws {
    let dir = tempDir()
    let codex = try fakeExecutable(dir: dir, name: "codex", exit: 0)
    #expect(await DispatchDelivery.codexQueue(codex: codex, path: dir, threadId: "019a-thread", text: "hi there"))
    #expect(recordedArgs(dir) == ["queue", "--thread", "019a-thread", "--message", "hi there", "PATH=\(dir)"])
    let failing = try fakeExecutable(dir: tempDir(), name: "codex", exit: 3)
    #expect(!(await DispatchDelivery.codexQueue(codex: failing, path: dir, threadId: "t", text: "x")))
    let slow = try fakeExecutable(dir: tempDir(), name: "codex", exit: 0, sleep: 5)
    #expect(
      !(await DispatchDelivery.codexQueue(codex: slow, path: dir, threadId: "t", text: "x", timeout: .milliseconds(200)))
    )
  }

  @Test func piInboxHoldsMessagesOnlyWhileTheExtensionAsks() {
    let clock = Mutex(0.0)
    let pi = PiInbox(now: { clock.withLock { $0 } })
    #expect(!pi.put("s", text: "early"))
    #expect(pi.take("s") == [])
    #expect(pi.put("s", text: "one") && pi.put("s", text: "two"))
    #expect(pi.take("s") == ["one", "two"])
    #expect(pi.take("s") == [])
    clock.withLock { $0 = 5_001 }
    #expect(!pi.put("s", text: "late"))
  }
}

/// A shell script that records its arguments (one per line, then `PATH=…`) in `<dir>/args` and exits with `exit`.
private func fakeExecutable(dir: String, name: String, exit: Int, sleep: Int = 0) throws -> String {
  let path = dir + "/" + name
  let script = """
    #!/bin/sh
    for a in "$@"; do printf '%s\\n' "$a"; done > "\(dir)/args"
    printf 'PATH=%s\\n' "$PATH" >> "\(dir)/args"
    \(sleep > 0 ? "/bin/sleep \(sleep)" : "")
    exit \(exit)

    """
  try Data(script.utf8).write(to: URL(fileURLWithPath: path))
  chmod(path, 0o755)
  return path
}

private func recordedArgs(_ dir: String) -> [String] {
  let text = String(decoding: FileManager.default.contents(atPath: dir + "/args") ?? Data(), as: UTF8.self)
  return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
}

@Suite struct DispatchServiceTests {
  private func service(
    userData: String, tmp: String, toolsOn: Bool = true, loginPath: String? = nil, codexConfig: String = "/nonexistent",
    owners: [String: String] = [:], gui: [String: Bool] = [:],
    answer: @escaping @Sendable (DispatchRequest) -> WaviResult? = { _ in nil }
  ) -> (DispatchService<String>, Captured<DispatchRequest>) {
    var options = DispatchService<String>.Options(
      userData: userData, cliCommand: ["/Applications/Wavi.app/Contents/MacOS/Wavi", "/x/out/main/wavi-cli.js"],
      toolsOn: { toolsOn }, loginPath: { loginPath }, codexConfig: codexConfig)
    options.tmpBase = tmp
    let sent = Captured<DispatchRequest>()
    let box = Mutex<DispatchService<String>?>(nil)
    let made = DispatchService<String>(
      options: options, ownerOf: { owners[$0] },
      send: { owner, request in
        sent.add(request)
        if let result = answer(request) {
          box.withLock { $0 }?.broker.answer(owner: owner, callId: request.callId, result: result)
        }
      },
      guiDelivery: { id, _ in gui[id] })
    box.withLock { $0 = made }
    return (made, sent)
  }

  @Test func writesTheWrapperSecretAndRequestFolders() throws {
    let userData = tempDir() + "/Wavi Dev"
    let tmp = tempDir()
    let (svc, _) = service(userData: userData, tmp: tmp)
    try svc.start()
    defer { svc.stop() }
    let wrapper = userData + "/bin/wavi"
    #expect(
      String(decoding: FileManager.default.contents(atPath: wrapper)!, as: UTF8.self)
        == "#!/bin/sh\n# Wavi's dispatch command (PRD F21), written by Wavi for its own sessions.\n"
        + "ELECTRON_RUN_AS_NODE='1' exec '/Applications/Wavi.app/Contents/MacOS/Wavi' '/x/out/main/wavi-cli.js' \"$@\"\n"
    )
    #expect(mode(wrapper) == 0o700)
    let secret = String(decoding: FileManager.default.contents(atPath: userData + "/dispatch/secret")!, as: UTF8.self)
    #expect(secret.utf8.count == 64 && mode(userData + "/dispatch/secret") == 0o600)
    #expect(try DispatchService<String>.profileSecret(dir: userData + "/dispatch") == secret)
    let root = try #require(svc.requestsRoot)
    #expect(
      root.hasPrefix(tmp + "/wavi-\(getuid())-")
        && (root as NSString).lastPathComponent.utf8.count == 10 + 6 + "\(getuid())".utf8.count)
  }

  @Test func aFolderOfTheRootsNameThatIsNotOursIsNotUsed() throws {
    let tmp = tempDir()
    let root = DispatchService<String>.requestsRoot(userData: "/u", base: tmp, uid: getuid())
    try Data().write(to: URL(fileURLWithPath: root))
    let other = DispatchService<String>.requestsRoot(userData: "/u", base: tmp, uid: getuid())
    #expect(other.hasPrefix(root + "-") && other.utf8.count == root.utf8.count + 13)
    #expect(DispatchService<String>.requestsRoot(userData: "/u", base: tmp, uid: getuid() + 1) != root)
  }

  @Test func launchAddsWaviForEveryAgentUnlessTurnedOff() throws {
    let userData = tempDir()
    let (svc, _) = service(userData: userData, tmp: tempDir())
    #expect(svc.launch(sessionId: "s1", agent: .claude, child: false) == nil)  // not started
    try svc.start()
    defer { svc.stop() }
    for agent in CliAgent.allCases {
      let launch = try #require(svc.launch(sessionId: "s-\(agent.rawValue)", agent: agent, child: false))
      let dir = try #require(launch.env["WAVI_DIR"])
      #expect(launch.env["WAVI_BIN"] == userData + "/bin/wavi" && launch.pathPrefix == userData + "/bin")
      #expect(launch.env["WAVI_TOKEN"]?.utf8.count == 40)
      #expect(FileManager.default.fileExists(atPath: dir + "/req"))
      let expected = Dispatch.instructionLaunch(
        agent, text: Dispatch.systemPrompt, leader: false, waviDir: dir)
      #expect(launch.extraArgs == expected.args, "\(agent)")
      for (name, value) in expected.env { #expect(launch.env[name] == value, "\(agent) \(name)") }
      for (name, text) in expected.files {
        #expect(try String(contentsOfFile: dir + "/" + name, encoding: .utf8) == text, "\(agent) \(name)")
      }
      #expect(launch.typedLeaderPrompt == nil, "\(agent)")
    }
    #expect(svc.launch(sessionId: "s", agent: .codex, child: true)?.extraArgs == [])
    let leader = svc.launch(sessionId: "s", agent: .claude, child: false, leader: true)
    #expect(leader?.extraArgs.first == "--permission-mode")
    #expect(leader?.extraArgs.contains("--append-system-prompt") == true)
    #expect(leader?.extraArgs.contains(Dispatch.systemPrompt + "\n\n" + Dispatch.leaderPrompt) == true)
    #expect(leader?.extraArgs.contains("--disallowedTools") == true)
    #expect(leader?.typedLeaderPrompt == nil)
    let codexLeader = svc.launch(sessionId: "s-codex", agent: .codex, child: false, leader: true)
    let codexDir = try #require(codexLeader?.env["WAVI_DIR"])
    #expect(
      codexLeader?.extraArgs.contains(
        "permissions.wavi-leader={extends=\":read-only\", filesystem={\(AgentLaunch.tomlString(codexDir))=\"write\"}}")
        == true)
    let piLeader = svc.launch(sessionId: "s-pi", agent: .pi, child: false, leader: true)
    #expect(piLeader?.extraArgs.contains("--exclude-tools") == true)
    #expect(piLeader?.extraArgs.contains("edit,write") == true)
    let instructionOnlyLeader = svc.launch(sessionId: "s-gemini", agent: .gemini, child: false, leader: true)
    #expect(instructionOnlyLeader?.extraArgs == [])
    #expect(
      instructionOnlyLeader?.typedLeaderPrompt
        == Dispatch.systemPrompt + "\n\n" + Dispatch.leaderPromptInstructionOnly)
    let kimiLeader = svc.launch(sessionId: "s-kimi", agent: .kimi, child: false, leader: true)
    #expect(kimiLeader?.extraArgs == ["--agent-file", kimiLeader?.env["WAVI_DIR"].map { $0 + "/kimi-agent.md" } ?? ""])
    let kimiFile =
      (try? String(contentsOfFile: (kimiLeader?.env["WAVI_DIR"] ?? "") + "/kimi-agent.md", encoding: .utf8)) ?? ""
    #expect(kimiFile.contains("disallowedTools:"))
    #expect(svc.launch(sessionId: "../x", agent: .claude, child: false) == nil)
    let (off, _) = service(userData: tempDir(), tmp: tempDir(), toolsOn: false)
    try off.start()
    defer { off.stop() }
    #expect(off.launch(sessionId: "s1", agent: .claude, child: false) == nil)
  }

  @Test func leaderArgsFollowTheCodexConfig() throws {
    let config = tempDir() + "/config.toml"
    let (svc, _) = service(userData: tempDir(), tmp: tempDir(), codexConfig: config)
    #expect(svc.leaderCheck() == LeaderCheck(codexSandboxMode: false))
    #expect(Array(svc.leaderWithoutDispatch(agent: .codex).args.suffix(2)) != ["--sandbox", "read-only"])
    try Data("sandbox_mode = \"workspace-write\"\n".utf8).write(to: URL(fileURLWithPath: config))
    #expect(svc.leaderCheck() == LeaderCheck(codexSandboxMode: true))
    #expect(Array(svc.leaderWithoutDispatch(agent: .codex).args.suffix(2)) == ["--sandbox", "read-only"])
    #expect(svc.leaderWithoutDispatch(agent: .claude).args.first == "--permission-mode")
    #expect(svc.leaderWithoutDispatch(agent: .pi).args == ["--exclude-tools", "edit,write"])
    #expect(svc.leaderWithoutDispatch(agent: .grok).args == ["--deny", "Edit", "--deny", "Write"])
    // With dispatch off, an agent has its limit flags or is told: never neither.
    for agent in CliAgent.allCases {
      let off = svc.leaderWithoutDispatch(agent: agent)
      #expect(off.args.isEmpty == (off.typedPrompt != nil), "\(agent)")
      if off.args.isEmpty { #expect(off.typedPrompt == Dispatch.leaderPromptWithoutDispatch, "\(agent)") }
    }
    #expect(svc.leaderWithoutDispatch(agent: .kimi).typedPrompt != nil)
    #expect(!Dispatch.leaderPromptWithoutDispatch.lowercased().contains("wavi"))
  }

  @Test func deliversThroughEachAgentsOwnChannel() async throws {
    let bin = tempDir()
    _ = try fakeExecutable(dir: bin, name: "codex", exit: 0)
    let inbox = InboxServer(path: tempDir() + "/c.sock")
    let owners = ["claude": "w", "codex": "w", "pi": "w", "gemini": "w", "aider": "w", "gui": "w"]
    let (svc, _) = service(
      userData: tempDir(), tmp: tempDir(), loginPath: "relative:\(bin)", owners: owners, gui: ["gui": true])
    func deliver(_ text: String, from owner: String = "w") async -> DeliverResult {
      await svc.deliver(json(text), from: owner)
    }
    #expect(await deliver(#"{"sessionId":"claude","agent":"claude","text":"hi"}"#) == .noChannel)
    _ = svc.hookEvent(
      "WaviInbox", agent: "claude", sessionId: "claude", payload: ClaudeInbox(socket: inbox.path, token: "t").json)
    #expect(await deliver(#"{"sessionId":"claude","agent":"claude","text":"hi"}"#) == .delivered)
    #expect(await deliver(#"{"sessionId":"codex","agent":"codex","text":"hi"}"#) == .noChannel)
    #expect(
      await deliver(#"{"sessionId":"codex","agent":"codex","text":"hi","agentSessionId":"019a2b3c-4d5e"}"#)
        == .delivered)
    #expect(recordedArgs(bin).prefix(5) == ["queue", "--thread", "019a2b3c-4d5e", "--message", "hi"])
    #expect(await deliver(#"{"sessionId":"pi","agent":"pi","text":"hi"}"#) == .noChannel)
    #expect(svc.hookEvent("WaviMessages", agent: "pi", sessionId: "pi", payload: nil) == #"{"messages":[]}"#)
    #expect(await deliver(#"{"sessionId":"pi","agent":"pi","text":"hi"}"#) == .delivered)
    #expect(svc.hookEvent("WaviMessages", agent: "pi", sessionId: "pi", payload: nil) == #"{"messages":["hi"]}"#)
    #expect(svc.hookEvent("WaviMessages", agent: "claude", sessionId: "pi", payload: nil) == "")
    #expect(await deliver(#"{"sessionId":"gemini","agent":"gemini","text":"hi"}"#) == .noChannel)
    #expect(await deliver(#"{"sessionId":"gui","agent":"claude","text":"hi"}"#) == .delivered)
    // Only the window that owns the session may deliver to it; a malformed request fails.
    #expect(await deliver(#"{"sessionId":"claude","agent":"claude","text":"hi"}"#, from: "other") == .failed)
    #expect(await deliver(#"{"sessionId":"claude","agent":"claude","text":" "}"#) == .failed)
  }

  /// The whole path `wavi` takes: a request file in the session's WAVI_DIR → the window → the answer file.
  @Test func answersARequestWrittenTheWayWaviWritesIt() async throws {
    let (svc, sent) = service(userData: tempDir(), tmp: tempDir(), owners: ["s1": "w"]) { request in
      request.command == .taskLs(all: true) ? .ok("#1 Write docs") : .fail(.notFound, "no")
    }
    try svc.start()
    defer { svc.stop() }
    let launch = try #require(svc.launch(sessionId: "s1", agent: .codex, child: true))
    let dir = launch.env["WAVI_DIR"]!
    ask(
      dir, "0011223344556677",
      json(#"{"v":1,"token":"\#(launch.env["WAVI_TOKEN"]!)","command":{"name":"task-ls","all":true}}"#))
    #expect(await answer(dir, "0011223344556677")?.stringify() == ##"{"ok":true,"text":"#1 Write docs"}"##)
    #expect(sent.all.map(\.sessionId) == ["s1"])
  }

  /// The real `wavi` (WaviCli) against this server: set WAVI_TEST_CLI to a built one (`swift build --product WaviCli`
  /// in mac/WaviPackage prints its folder with `--show-bin-path`) to run it.
  @Test(
    .enabled(if: ProcessInfo.processInfo.environment["WAVI_TEST_CLI"] != nil),
    arguments: [
      (["task", "ls", "--all"], 0, "#1 Write docs\n"),
      (["run", "nope", "x"], 1, "[invalid_request] Unknown agent \"nope\". One of: "),
      (["read", "zz", "--json"], 1, #"{"ok":false,"failure":"not_found","text":"no"}"# + "\n"),
    ])
  func theRealWaviCli(args: [String], status: Int32, prefix: String) async throws {
    let env = ProcessInfo.processInfo.environment
    let (svc, _) = service(userData: tempDir(), tmp: tempDir(), owners: ["s1": "w"]) { request in
      request.command == .taskLs(all: true) ? .ok("#1 Write docs") : .fail(.notFound, "no")
    }
    try svc.start()
    defer { svc.stop() }
    let launch = try #require(svc.launch(sessionId: "s1", agent: .codex, child: true))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: env["WAVI_TEST_CLI"]!)
    process.arguments = args
    process.environment = [
      "WAVI_DIR": launch.env["WAVI_DIR"]!, "WAVI_TOKEN": launch.env["WAVI_TOKEN"]!, "PATH": "/usr/bin:/bin",
    ]
    let out = Pipe()
    process.standardOutput = out
    try process.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    #expect(process.terminationStatus == status, "\(text)")
    #expect(text.hasPrefix(prefix), "\(text)")
  }
}
