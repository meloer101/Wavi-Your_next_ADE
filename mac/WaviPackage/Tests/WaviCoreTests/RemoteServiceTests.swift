// 手机远程's service (src/main/remote/index.ts): the server's lifecycle on the loopback with a profile of the test's
// own, 设置 · 手机's status from fake addresses and names, and the phone's requests routed to fake windows, hooks, GUI
// sessions and reads.
import Foundation
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

private struct RemoteReadFailed: Error {}

private final class RemoteFakes: Sendable {
  let dir: String
  let settings = Mutex<(enabled: Bool, port: Int)>((false, 0))
  let asks = Mutex<[(RemoteWindowTarget, RemoteWindowCommand)]>([])
  let statuses = Mutex<[RemoteStatus]>([])
  /// What the window answers; nil: no such window.
  let answer = Mutex<RemoteResult?>(.ok(nil))
  let held = Mutex<Set<String>>([])
  let hookAnswers = Mutex<[String]>([])
  let guiAnswers = Mutex<[GuiAnswer]>([])
  let tailscale = Mutex<String?>(nil)
  let transcript = Mutex<String?>(nil)

  init() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-remote-service-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    dir = url.resolvingSymlinksInPath().path
  }

  var deps: RemoteServiceDeps {
    RemoteServiceDeps(
      userData: dir + "/profile", attachmentsDir: dir + "/attachments", version: "1.0.0",
      settings: { self.settings.withLock { $0 } }, lang: { .en },
      host: RemoteHost(
        interfaces: {
          [
            NetworkAddress(address: "127.0.0.1", ipv4: true, isInternal: true),
            NetworkAddress(address: "100.101.102.103", ipv4: true, isInternal: false),
            NetworkAddress(address: "192.168.1.20", ipv4: true, isInternal: false),
          ]
        }, hostName: { "Test-Mac.local" },
        run: { program, _, _ in
          if program == "/usr/sbin/scutil" { return "Test Mac\n" }
          if program == "/usr/local/bin/tailscale" { return self.tailscale.withLock { $0 } }
          return nil
        }, exists: { $0 == "/usr/local/bin/tailscale" && self.tailscale.withLock { $0 } != nil }),
      windows: RemoteWindows(
        ask: { target, command in
          self.asks.withLock { $0.append((target, command)) }
          return self.answer.withLock { $0 }
        }, status: { status in self.statuses.withLock { $0.append(status) } }),
      agents: RemoteAgents(
        transcriptSource: { _ in self.transcript.withLock { $0 }.map { FeedSource(agent: .claude, path: $0) } },
        dataDirs: AgentDataDirs(claudeProjects: [dir + "/claude"], codexHome: dir + "/codex"),
        promptHeld: { id in self.held.withLock { $0.contains(id) } },
        respond: { id, decision in
          self.hookAnswers.withLock { $0.append("\(id) \(decision.rawValue)") }
          return true
        },
        answer: { id, answers in
          self.hookAnswers.withLock { $0.append("\(id) \(answers.keys)") }
          return true
        }, isGuiSession: { $0 == "gui" },
        answerGui: { _, answer in
          self.guiAnswers.withLock { $0.append(answer) }
          return true
        }),
      reads: RemoteReads(
        newSessionInfo: { _ in throw RemoteReadFailed() },
        agents: { AgentAvailability(agents: [.codex: true, .claude: true, .pi: false], adapters: [:]) },
        listBoard: { _, _, _ in .gh(.missing) }, boardDetail: { _, _, _ in .failed(message: "gh failed") },
        prStart: { _, _ in .failed(message: "no head") }, changes: { _, _ in nil }, fileDiff: { _ in "diff" },
        file: { _, path in .object(JSONObject([("path", .string(path))])) }, encodeNewSessionInfo: { _ in .null },
        encodeBoard: { _ in .null }, encodeDetail: { _ in .string("detail") }, encodeChanges: { _ in .null }),
      listenHost: "127.0.0.1", toJpeg: { _, _ in throw RemoteReadFailed() })
  }

  func cleanUp() { try? FileManager.default.removeItem(atPath: dir) }
}

private let windowList = OrderedJSON.parse(
  #"""
  {"projects":[{"id":"p1","name":"acme-web"}],
   "sessions":[{"id":"s1","projectId":"p1","title":"t","agent":"claude","status":"running","activity":1},
               {"id":"gui","projectId":"p1","title":"g","agent":"claude","status":"running","activity":2}],
   "folders":{"s1":{"cwd":"/Users/me/acme","base":"main","agentSession":"0f1e-22"},"gui":{"cwd":"/Users/me/acme"}},
   "roots":{"p1":"/Users/me/acme"}}
  """#)

private func connection() -> RemoteConnection { RemoteConnection(id: "c1", deviceId: "d1", send: { _ in }) }

private func ask(_ service: RemoteService, _ command: PhoneCommand) async throws -> RemoteResult {
  try await service.handle(connection(), PhoneRequest(id: 1, command: command))
}

private func question(_ id: String, _ session: String, at: Double) -> PendingPrompt {
  .question(
    QuestionPrompt(
      id: id, sessionId: session, questions: [AgentQuestion(question: "Which?", multiSelect: false, options: [])],
      createdAt: at))
}

@Test func offTheStatusListsTheDevicesOnly() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let store = DeviceStore(io: .file(dir: RemoteFiles.dataDir(userData: fakes.dir + "/profile")))
  _ = try store.add(name: "iPhone")
  let service = RemoteService(fakes.deps)
  await service.start()
  await service.settled()
  let status = await service.status(withCode: true)
  #expect(status.listening == false && status.addresses.isEmpty && status.pairing == nil)
  #expect(status.devices.map(\.name) == ["iPhone"])
  #expect(status.devices.first?.online == false)
  #expect(fakes.statuses.withLock { $0 }.count == 1)
}

@Test func theServerFollowsTheSettings() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  fakes.settings.withLock { $0 = (true, 0) }
  let service = RemoteService(fakes.deps)
  await service.start()
  await service.settled()
  // The Mac's name comes from scutil once it answered.
  try await Task.sleep(for: .milliseconds(50))
  var status = await service.status(withCode: false)
  #expect(status.listening)
  #expect(status.pairing == nil)
  let port = try #require(status.addresses.first.flatMap { URL(string: $0.url)?.port })
  #expect(status.addresses.map(\.host) == ["100.101.102.103", "192.168.1.20:\(port)"])

  status = await service.newCode()
  let pairing = try #require(status.pairing)
  #expect(pairing.code.count == 6)
  let data = Remote.decodeBase64(String(pairing.link.dropFirst("wavi://pair?d=".count)))
  let offer = try #require(OrderedJSON.parse(String(decoding: data, as: UTF8.self))?.object)
  #expect(offer["name"]?.string == "Test Mac")
  #expect(offer["urls"]?.array?.count == 2)
  #expect(offer["key"]?.string?.isEmpty == false)
  // The Mac's key was made once and kept private.
  let pem = RemoteFiles.dataDir(userData: fakes.dir + "/profile") + "/identity.pem"
  let mode = try FileManager.default.attributesOfItem(atPath: pem)[.posixPermissions] as? Int
  #expect(mode == 0o600)
  // Already showing: a status without asking keeps it.
  #expect(await service.status(withCode: false).pairing?.code == pairing.code)
  await service.closePairing()
  #expect(await service.status(withCode: false).pairing == nil)
  #expect(service.phonesConnected() == false)

  fakes.settings.withLock { $0 = (false, 0) }
  await service.settingsChanged()
  await service.settled()
  #expect(await service.status(withCode: true).listening == false)
  #expect(fakes.statuses.withLock { $0 }.last?.listening == false)
}

@Test func theMagicDNSNameStandsInForTheTailscaleAddress() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  fakes.settings.withLock { $0 = (true, 0) }
  fakes.tailscale.withLock { $0 = #"{"Self":{"DNSName":"mac.tail1.ts.net."}}"# }
  let service = RemoteService(fakes.deps)
  await service.start()
  await service.settled()
  var hosts: [String] = []
  for _ in 0..<50 {
    hosts = await service.status(withCode: false).addresses.map(\.host)
    if hosts.first == "mac.tail1.ts.net" { break }
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(hosts.first == "mac.tail1.ts.net")
  await service.stop()
}

@Test func requestsForSessionsTheWindowDoesNotListAreRefused() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let service = RemoteService(fakes.deps)
  for command: PhoneCommand in [
    .interrupt(session: "nope"), .feed(session: "nope", before: nil), .watch(session: "nope"),
    .send(session: "nope", text: "hi", photos: []), .exits(session: "nope"), .archive(session: "nope"),
    .changes(session: "nope"), .file(session: "nope", path: "a"),
  ] {
    #expect(try await ask(service, command) == .failed("The session doesn't exist"), "\(command)")
  }
  #expect(try await ask(service, .newSessionInfo(project: "nope")) == .failed("The project doesn't exist"))
  #expect(fakes.asks.withLock { $0 }.isEmpty)
}

@Test func windowCommandsGoToTheRightWindow() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let service = RemoteService(fakes.deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))

  #expect(try await ask(service, .interrupt(session: "s1")) == .ok(nil))
  #expect(try await ask(service, .send(session: "s1", text: "hi", photos: [])) == .ok(nil))
  #expect(try await ask(service, .exits(session: "s1")) == .ok(nil))
  let request = RemoteNewSession(
    project: "p1", workdir: .worktree, agent: .codex, base: "", branch: "x", prompt: nil, model: "", task: nil)
  #expect(try await ask(service, .newSession(request)) == .ok(nil))
  let asks = fakes.asks.withLock { $0 }
  #expect(asks.map(\.0) == [.owner("s1"), .ownerOrMain("s1"), .main, .main])
  #expect(asks[1].1 == .send(session: "s1", text: "hi", paths: []))
  guard case .newSession(let passed, let paths) = asks[3].1 else {
    Issue.record("not a new session")
    return
  }
  #expect(passed.base == nil && passed.model == nil && passed.branch == "x" && paths.isEmpty)

  fakes.answer.withLock { $0 = nil }
  #expect(try await ask(service, .archive(session: "s1")) == .failed("No window on the Mac has this session open"))
  #expect(
    try await ask(service, .newSession(RemoteNewSession(project: "p9", workdir: .current, agent: .claude)))
      == .failed("The project doesn't exist"))
}

/// 新建会话's files are written before the window answers; a refusal leaves none behind, a slow window keeps them.
@Test func aRefusedNewSessionLeavesNoFiles() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let service = RemoteService(fakes.deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))
  var request = RemoteNewSession(project: "p1", workdir: .current, agent: .claude)
  request.photos = [RemotePhoto(data: Data("%PDF-1.7".utf8).base64EncodedString(), name: "a.pdf")]
  fakes.answer.withLock { $0 = .failed("Claude Code isn't installed on the Mac") }
  #expect(try await ask(service, .newSession(request)) == .failed("Claude Code isn't installed on the Mac"))
  let left = (try? FileManager.default.contentsOfDirectory(atPath: fakes.dir + "/attachments")) ?? []
  #expect(left.isEmpty)
  fakes.answer.withLock { $0 = .ok(nil) }
  #expect(try await ask(service, .newSession(request)) == .ok(nil))
  guard case .newSession(_, let paths) = fakes.asks.withLock({ $0 }).last?.1 else {
    Issue.record("not a new session")
    return
  }
  #expect(paths.count == 1 && paths[0].hasSuffix("-a.pdf") && FileManager.default.fileExists(atPath: paths[0]))
}

@Test func aPhotoThatIsNotAPictureIsRefusedBeforeTheWindow() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let service = RemoteService(fakes.deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))
  let result = try await ask(
    service, .send(session: "s1", text: "", photos: [RemotePhoto(data: Remote.base64url(Data("text".utf8)))]))
  #expect(result == .failed(PhotoProblem.unsupported.message(.en)))
  #expect(fakes.asks.withLock { $0 }.isEmpty)
}

@Test func hookPromptsAreListedAndAnswered() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  fakes.settings.withLock { $0 = (true, 0) }
  let service = RemoteService(fakes.deps)
  await service.start()
  await service.settled()
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))

  await service.promptAppeared(question("q2", "s1", at: 20))
  await service.promptAppeared(question("q1", "s1", at: 10))
  // A GUI session's hook prompt belongs to its card; a session the phone does not have is listed only once it does.
  await service.promptAppeared(question("qg", "gui", at: 5))
  await service.promptAppeared(question("qx", "other", at: 1))
  fakes.held.withLock { $0 = ["q1"] }
  let listed = await service.visiblePrompts()
  #expect(listed.map(\.id) == ["q1", "q2"])
  #expect(listed.map(\.json).first?.object?["answerable"] == .bool(true))

  var answers = JSRecord<String>()
  answers["Which?"] = "A"
  #expect(try await ask(service, .answer(prompt: "q1", answers: answers)) == .ok(nil))
  #expect(fakes.hookAnswers.withLock { $0 } == ["q1 [\"Which?\"]"])
  // A question is not a permission request.
  #expect(
    try await ask(service, .permission(prompt: "q1", decision: .allowOnce, message: nil))
      == .failed("Already handled in the terminal"))
  await service.promptResolved("q1")
  #expect(await service.visiblePrompts().map(\.id) == ["q2"])
  #expect(
    try await ask(service, .answer(prompt: "q1", answers: answers)) == .failed("Already answered in the terminal"))

  // An unheld permission request is not listed: an answer from the phone would not reach the agent.
  let permission = PendingPrompt.permission(
    PermissionPrompt(
      id: "p1", sessionId: "s1", tool: "Bash", input: ["command": .string("ls"), "a": .number(1)], summary: "运行 ls",
      canAllowAlways: false, createdAt: 30))
  await service.promptAppeared(permission)
  #expect(await service.visiblePrompts().map(\.id) == ["q2"])
  fakes.held.withLock { $0 = ["p1"] }
  await service.promptAppeared(permission)
  let shown = await service.visiblePrompts()
  #expect(shown.map(\.id) == ["q2", "p1"])
  #expect(shown.last?.json.object?["input"]?.stringify() == #"{"a":1,"command":"ls"}"#)
  #expect(try await ask(service, .permission(prompt: "p1", decision: .deny, message: nil)) == .ok(nil))
  #expect(fakes.hookAnswers.withLock { $0 }.last == "p1 deny")
  await service.stop()
}

@Test func guiPromptsAreAnsweredThroughTheirSession() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let service = RemoteService(fakes.deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))
  await service.guiPromptsChanged("gui", [.plan(id: "plan-1", plan: "do it")])
  let id = GuiPromptsLogic.remotePromptId("gui", "plan-1")
  let listed = await service.visiblePrompts().map(\.id)
  #expect(listed == [id], "\(listed) \(id)")
  #expect(try await ask(service, .plan(prompt: id, decision: .keepPlanning, message: "more")) == .ok(nil))
  #expect(fakes.guiAnswers.withLock { $0 } == [.plan(id: "plan-1", decision: .keepPlanning, message: "more")])
  // A plan offers no permission options.
  #expect(
    try await ask(service, .permission(prompt: id, decision: .allowOnce, message: nil))
      == .failed("This request doesn't offer that option"))
  await service.guiPromptsChanged("gui", [])
  #expect(
    try await ask(service, .plan(prompt: id, decision: .approveAsk, message: nil))
      == .failed("Already handled in the terminal"))
}

@Test func readsAnswerAsTheTSDoes() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let service = RemoteService(fakes.deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))
  #expect(try await ask(service, .changes(session: "s1")) == .failed("Not a git repository"))
  #expect(
    try await ask(service, .diff(session: "s1", path: "a", scope: .committed, oldPath: nil, untracked: false))
      == .failed("No base branch to compare with"))
  #expect(
    try await ask(service, .diff(session: "s1", path: "a", scope: .uncommitted, oldPath: nil, untracked: true))
      == .ok(.object(JSONObject([("text", .string("diff"))]))))
  #expect(try await ask(service, .file(session: "s1", path: "b")) == .ok(.object(JSONObject([("path", .string("b"))]))))
  #expect(
    try await ask(service, .githubBoard(scope: .all, force: false))
      == .ok(.object(JSONObject([("gh", .string("missing"))]))))
  #expect(try await ask(service, .githubDetail(project: "p1", kind: .issue, number: 1)) == .ok(.string("detail")))
  #expect(try await ask(service, .githubStart(project: "p1", kind: .issue, number: 1)) == .failed("gh failed"))
  await #expect(throws: RemoteReadFailed.self) { try await ask(service, .newSessionInfo(project: "p1")) }
}

@Test func theWatchedSessionsPageComesFromItsTranscript() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let path = fakes.dir + "/t.jsonl"
  try "".write(toFile: path, atomically: true, encoding: .utf8)
  fakes.transcript.withLock { $0 = path }
  let service = RemoteService(fakes.deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))
  let page = try await ask(service, .watch(session: "s1"))
  #expect(page == .ok(.object(JSONObject([("items", .array([])), ("start", .number(0)), ("total", .number(0))]))))
  // The window is told to show it, without the phone waiting for that.
  for _ in 0..<50 where fakes.asks.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
  #expect(fakes.asks.withLock { $0.map(\.1) } == [.open(session: "s1")])
  #expect(try await ask(service, .watch(session: nil)) == .ok(nil))
  // Its terminal is shown only to a phone that looks at it: one asked for after the phone left is refused.
  let phone = connection()
  let terminal = PhoneRequest(id: 2, command: .terminal(session: "s1", cols: 51, rows: 40))
  _ = try await service.handle(phone, PhoneRequest(id: 1, command: .watch(session: "s1")))
  #expect(try await service.handle(phone, terminal) == .ok(nil))
  _ = try await service.handle(phone, PhoneRequest(id: 3, command: .watch(session: nil)))
  #expect(try await service.handle(phone, terminal) != .ok(nil))
  _ = try await ask(service, .restart(session: "s1"))
  #expect(fakes.asks.withLock { $0.last?.1 } == .restart(session: "s1"))
}

@Test func claudesTranscriptIsFoundBeforeAnyHookNamedIt() throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let list = try #require(Remote.parseWindowSessions(windowList))
  let agents = fakes.deps.agents
  let folder = fakes.dir + "/claude/-Users-me-acme"
  #expect(RemoteService.feedSource("s1", sessions: list, agents: agents, exists: { _ in false }) == nil)
  try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
  try "".write(toFile: folder + "/0f1e-22.jsonl", atomically: true, encoding: .utf8)
  let found = RemoteService.feedSource(
    "s1", sessions: list, agents: agents, exists: { FileManager.default.fileExists(atPath: $0) })
  #expect(found == FeedSource(agent: .claude, path: folder + "/0f1e-22.jsonl"))
  // Only a session with its conversation id.
  #expect(RemoteService.feedSource("gui", sessions: list, agents: agents, exists: { _ in true }) == nil)
}

@Test func theMacsAddressesAreRead() {
  let addresses = RemoteHost.networkInterfaces()
  #expect(addresses.contains { $0.address == "127.0.0.1" && $0.ipv4 && $0.isInternal })
}

@Test func scheduledTasksAreListedSavedAndActedOnFromThePhone() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let schedules = ScheduleService(
    path: fakes.dir + "/schedules.json", projectRoot: { _ in nil }, fire: { _ in false }, changed: { _ in },
    paused: { false }, agentsMayCreate: { false }, lang: { .en }, now: { 1_766_000_000_000 },
    newId: { "task1" })
  var deps = fakes.deps
  deps.schedules = schedules
  let service = RemoteService(deps)
  var draft = ScheduleDraft(
    name: "Nightly e2e", enabled: true,
    action: .new(.init(projectId: "p1", base: "main", agent: .codex, ui: .cli, autoArchive: true)),
    prompt: "run e2e", timing: .daily(time: "23:00"), until: "2027-01-31", missed: .catchUp)

  guard case .ok(let created) = try await ask(service, .scheduleSave(schedule: nil, draft: draft)),
    let item = created?.object?["item"]?.object
  else {
    Issue.record("not saved")
    return
  }
  #expect(item["id"] == .string("task1") && item["until"] == .string("2027-01-31"))
  #expect(item["next"]?.number != nil && item["runs"] == .array([]))

  // An edit without `until` clears the end date; an unknown task is refused, not created.
  draft.until = nil
  draft.name = "Nightly e2e (Codex)"
  #expect(
    try await ask(service, .scheduleSave(schedule: "nope", draft: draft))
      == .failed("That scheduled task does not exist"))
  _ = try await ask(service, .scheduleSave(schedule: "task1", draft: draft))
  #expect(await schedules.list().map(\.name) == ["Nightly e2e (Codex)"])
  #expect(await schedules.list().first?.until == nil)

  #expect(try await ask(service, .scheduleAct(schedule: "task1", act: .off)) == .ok(nil))
  guard case .ok(let listed) = try await ask(service, .schedules),
    let first = listed?.object?["items"]?.array?.first?.object
  else {
    Issue.record("no list")
    return
  }
  #expect(first["enabled"] == .bool(false) && first["next"] == nil)

  #expect(try await ask(service, .scheduleAct(schedule: "task1", act: .remove)) == .ok(nil))
  #expect(await schedules.list().isEmpty)

  #expect(
    try await ask(service, .scheduleAct(schedule: "task1", act: .on)) == .failed("That scheduled task does not exist"))
  // The file keeps 100: the 101st is refused rather than dropped on the next read.
  for _ in 0..<ScheduleLimits.maxSchedules { _ = try await schedules.create(draft.json) }
  #expect(
    try await ask(service, .scheduleSave(schedule: nil, draft: draft))
      == .failed("The scheduled task could not be saved"))
  #expect(await schedules.list().count == ScheduleLimits.maxSchedules)
}

@Test func automationSwitchesAndInstructionFilesFromThePhone() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let home = fakes.dir + "/home"
  try FileManager.default.createDirectory(atPath: home + "/.claude", withIntermediateDirectories: true)
  try "# rules\n".write(toFile: home + "/.claude/CLAUDE.md", atomically: true, encoding: .utf8)
  let patches = Mutex<[OrderedJSON]>([])
  var deps = fakes.deps
  deps.appSettings = RemoteAppSettings(
    read: { AppSettings.sanitize(nil) }, update: { patch in patches.withLock { $0.append(patch) } })
  deps.instructions = InstructionFileService(
    home: { home }, detect: { AgentAvailability(agents: [.claude: true], adapters: [:]) })
  let service = RemoteService(deps)

  guard case .ok(let listed) = try await ask(service, .macSettings),
    let switches = listed?.object?["switches"]?.object
  else {
    Issue.record("no switches")
    return
  }
  #expect(switches["power.keepAwake"] == .bool(true) && switches["archive.afterMerge"] == .bool(false))
  #expect(switches.keys.count == MacSwitch.allCases.count)
  #expect(listed?.object?["portBase"] == .number(AppSettings.sanitize(nil).portBase))
  #expect(try await ask(service, .portBase(value: 4100)) == .ok(nil))
  #expect(
    patches.withLock { $0.last } == .object(JSONObject([("ports", .object(JSONObject([("base", .number(4100))])))])))
  guard case .ok(let agents) = try await ask(service, .agents), let rows = agents?.object?["items"]?.array else {
    Issue.record("no agents")
    return
  }
  // The fakes have Codex and Claude installed, Pi not; every CLI has its install command.
  let codex = rows.first { $0.object?["agent"] == .string("codex") }?.object
  let pi = rows.first { $0.object?["agent"] == .string("pi") }?.object
  #expect(rows.count == CliAgent.allCases.count && codex?["installed"] == .bool(true) && codex?["precise"] != nil)
  #expect(pi?["installed"] == .bool(false) && pi?["precise"] == nil && pi?["install"]?.string?.isEmpty == false)
  #expect(try await ask(service, .macSetting(key: .schedulesPaused, value: true)) == .ok(nil))
  #expect(
    patches.withLock { $0.last } == .object(JSONObject([("schedules", .object(JSONObject([("paused", .bool(true))])))]))
  )

  guard case .ok(let files) = try await ask(service, .instructions),
    let first = files?.object?["items"]?.array?.first?.object
  else {
    Issue.record("no files")
    return
  }
  #expect(first["path"] == .string("~/.claude/CLAUDE.md") && first["exists"] == .bool(true))
  guard case .ok(let read) = try await ask(service, .instructionRead(agent: .claude)) else {
    Issue.record("not read")
    return
  }
  #expect(read?.object?["text"] == .string("# rules\n"))

  // Written over the text the phone read; refused once the file changed on the Mac.
  #expect(
    try await ask(service, .instructionWrite(agent: .claude, text: "# rules\n- 中文\n", previous: "# rules\n"))
      == .ok(nil))
  #expect(try String(contentsOfFile: home + "/.claude/CLAUDE.md", encoding: .utf8) == "# rules\n- 中文\n")
  #expect(
    try await ask(service, .instructionWrite(agent: .claude, text: "x", previous: "# rules\n"))
      == .failed("This file changed on the Mac; open it again to edit it"))
}

@Test func issueRulesListEveryProjectAndSaveOne() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let saved = Mutex<[(String, OrderedJSON)]>([])
  var scans = JSRecord<IssueWatchScan>()
  scans["p1"] = .ok(GitHubRepo(host: "github.com", owner: "acme", name: "web"))
  let state = IssueWatchState(
    settings: IssueWatchSettings(intervalMinutes: 5, concurrent: 2, daily: 10),
    projects: [
      IssueWatchProjectSettings(
        projectId: "p1", enabledAt: 1,
        draft: IssueWatchProjectDraft(enabled: true, mode: .all, label: "wavi", agent: .claude, ui: .gui))
    ], scans: scans, issues: [])
  var deps = fakes.deps
  deps.issues = RemoteIssueWatch(
    state: { state },
    saveProject: { id, draft in
      saved.withLock { $0.append((id, draft)) }
      return state
    }, saveSettings: { _ in state })
  let service = RemoteService(deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))

  guard case .ok(let rules) = try await ask(service, .issueRules), let rows = rules?.object?["projects"]?.array else {
    Issue.record("no rules")
    return
  }
  let first = rows.first?.object
  #expect(
    first?["project"] == .string("p1") && first?["github"] == .string("ok") && first?["repo"] == .string("acme/web"))
  #expect(first?["draft"]?.object?["enabled"] == .bool(true) && first?["today"] == .number(0))
  #expect(rules?.object?["agents"]?.array?.isEmpty == false)

  let draft = IssueWatchProjectDraft(enabled: true, mode: .members, label: "wavi", agent: .codex, ui: .cli)
  guard case .ok = try await ask(service, .issueProject(project: "p1", draft: draft)) else {
    Issue.record("not saved")
    return
  }
  #expect(saved.withLock { $0.map(\.0) } == ["p1"])
  // A level the settings row does not offer for this agent in this 界面 is refused.
  if let other = GuiPermission.allCases.first(where: { !IssueWatch.permissionLevels(draft).contains($0) }) {
    var odd = draft
    odd.permission = other
    #expect(
      try await ask(service, .issueProject(project: "p1", draft: odd)) == .failed(RemoteHandlerText.noOption.text(.en)))
  }
  // A project the window does not have is refused, not created.
  #expect(try await ask(service, .issueProject(project: "nope", draft: draft)) == .failed("The project doesn't exist"))
}

@Test func filesListAFolderOfTheSessionsFolder() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let root = fakes.dir + "/acme"
  try FileManager.default.createDirectory(atPath: root + "/src", withIntermediateDirectories: true)
  try FileManager.default.createDirectory(atPath: root + "/.git", withIntermediateDirectories: true)
  try "x".write(toFile: root + "/README.md", atomically: true, encoding: .utf8)
  let files = WorktreeFileService(runner: GitRunner(lang: .en))
  var deps = fakes.deps
  deps.reads.listDir = { _, dir in try files.listSessionDir(root, dir: dir, protectedFolders: []) }
  let service = RemoteService(deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))
  guard case .ok(let listed) = try await ask(service, .files(session: "s1", dir: "")),
    let entries = listed?.object?["entries"]?.array
  else {
    Issue.record("no entries")
    return
  }
  // Folders first, .git left out.
  #expect(entries.map { $0.object?["name"]?.string } == ["src", "README.md"])

  // A home session's protected folder stays out, also behind a link to it inside the folder.
  try FileManager.default.createDirectory(atPath: root + "/Documents/secret", withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(atPath: root + "/docs-link", withDestinationPath: root + "/Documents")
  // As the service resolves it (/var is /private/var), so the protected folder is inside the root.
  let realRoot = try FileSystem.realPath(root)
  let guarded = try files.listSessionDir(root, dir: "", protectedFolders: [realRoot + "/Documents"]).map(\.name)
  #expect(!guarded.contains("Documents") && !guarded.contains("docs-link"))
  #expect(try files.listSessionDir(root, dir: "docs-link", protectedFolders: [realRoot + "/Documents"]).isEmpty)
  #expect(try await ask(service, .files(session: "nope", dir: "")) == .failed("The session doesn't exist"))
}

@Test func aReviewByAnotherAgentGoesToTheMainWindow() async throws {
  let fakes = try RemoteFakes()
  defer { fakes.cleanUp() }
  let service = RemoteService(fakes.deps)
  await service.windowSessionsChanged(try #require(Remote.parseWindowSessions(windowList)))
  fakes.answer.withLock { $0 = .ok(.object(JSONObject([("session", .string("s9"))]))) }
  #expect(
    try await ask(service, .review(session: "s1", agent: .codex))
      == .ok(.object(JSONObject([("session", .string("s9"))]))))
  #expect(fakes.asks.withLock { $0.last?.1 } == .review(session: "s1", agent: .codex))
  #expect(try await ask(service, .review(session: "nope", agent: .codex)) == .failed("The session doesn't exist"))
}
