// Plan usage's side effects (PRD F11, §6.6 / §6.7): the store's two files (usage-store.test.ts), the poller's cadence on
// a hand-driven clock (plan-usage-poller.test.ts) and the account reads through a login shell (account-usage.test.ts).
// The login shell and the `claude` / `codex` executables are fakes in a temporary folder that record their arguments
// and answer with canned lines; the real CLIs, the user's shell and its rc files are never run.
import Foundation
import Synchronization
import Testing
import WaviKit

@testable import WaviCore

/// A temporary folder with a fake login shell (records its arguments and each start, prints rc noise, then runs the
/// command with /bin/sh on a PATH of fake CLIs) and the fake CLIs in `bin`.
private final class FakeCLIs: Sendable {
  let dir: String
  var bin: String { dir + "/bin" }
  var shellPath: String { dir + "/login-shell" }

  init() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-account-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: dir + "/bin", withIntermediateDirectories: true)
    try script(
      shellPath,
      """
      #!/bin/sh
      printf '%s\\n' "$@" > "$0.args"
      echo start >> "$0.starts"
      echo 'rc noise'
      exec /bin/sh -c "$4"
      """)
  }

  deinit { try? FileManager.default.removeItem(atPath: dir) }

  /// The shell with a TR_ variable set (it must not reach the CLI) and no PATH but the fakes' and the system's.
  var shell: AccountShell {
    AccountShell(
      path: shellPath, environment: ["PATH": bin + ":/usr/bin:/bin", "HOME": dir, "TR_SESSION_ID": "s1"],
      directory: dir)
  }

  /// A fake CLI that records its arguments after its name (one per line) and its TR_ environment, then runs `body`.
  func tool(_ name: String, _ body: String) throws {
    try script(
      bin + "/" + name,
      """
      #!/bin/sh
      printf '%s\\n' "$@" > "\(dir)/\(name).argv"
      env | grep '^TR_' > "\(dir)/\(name).env"
      \(body)
      """)
  }

  func text(_ name: String) -> String {
    (try? String(contentsOfFile: dir + "/" + name, encoding: .utf8)) ?? ""
  }

  var starts: Int { text("login-shell.starts").split(separator: "\n").count }

  private func script(_ path: String, _ text: String) throws {
    try Data((text + "\n").utf8).write(to: URL(fileURLWithPath: path))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
  }
}

private let at = 1_792_413_000_000.0

/// A line inside a double-quoted shell string.
private func quoted(_ json: String) -> String { json.replacingOccurrences(of: "\"", with: "\\\"") }

private func claudeBody(_ usageLine: String) -> String {
  """
  while IFS= read -r line; do
    case "$line" in
      *'"initialize"'*) echo '{"type":"system","subtype":"init"}'; echo '{"type":"control_response","response":{"subtype":"success","request_id":"init","response":{}}}' ;;
      *'"get_usage"'*) echo '\(usageLine)' ;;
    esac
  done
  """
}

private func claudeAnswer(_ response: String) -> String {
  #"{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":\#(response)}}"#
}

private func codexBody(reply: String, login: String) -> String {
  """
  while IFS= read -r line; do
    id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
    case "$line" in
      *'"initialize"'*) echo "{\\"id\\":$id,\\"result\\":{}}" ;;
      *'"account/read"'*) echo "{\\"id\\":$id,\(quoted(login))}" ;;
      *'excludeResetCreditDetails'*) echo "{\\"id\\":$id,\(quoted(reply))}"
        echo '{"method":"account/rateLimits/updated","params":{"rateLimits":{"limitId":"codex_bengalfox","primary":{"usedPercent":99,"windowDurationMins":300}}}}'
        echo '{"method":"account/rateLimits/updated","params":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":42,"windowDurationMins":300,"resetsAt":1792420883}}}}' ;;
    esac
  done
  """
}

private let codexResult =
  #"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":41,"windowDurationMins":300,"resetsAt":1792420883},"#
  + #""secondary":null},"rateLimitsByLimitId":null}"#
private let plusLogin = #""result":{"account":{"type":"chatgpt","planType":"plus"}}"#

private func detail(_ outcome: PollOutcome) -> String {
  switch outcome {
  case .ok: ""
  case .unsupported(_, let detail), .error(let detail, _): detail
  }
}

private func state(_ outcome: PollOutcome) -> String {
  switch outcome {
  case .ok: "ok"
  case .unsupported(let state, _): state.rawValue
  case .error: "error"
  }
}

/// A Codex account answer of one 5-hour window.
private func codexUsage(_ percent: Double, at: Double = 0, resetsAt: Double? = nil) -> VendorUsage {
  var primary: [String: JSONValue] = ["usedPercent": .number(percent), "windowDurationMins": .number(300)]
  if let resetsAt { primary["resetsAt"] = .number(resetsAt / 1000) }
  return SessionMeta.parseCodexAccountRateLimits(
    .object(["rateLimits": .object(["primary": .object(primary)])]), at: at)!
}

/// Collects what callbacks received.
private final class Recorder<T: Sendable>: Sendable {
  private let items = Mutex<[T]>([])
  func add(_ item: T) { items.withLock { $0.append(item) } }
  var all: [T] { items.withLock { $0 } }
}

@Suite(.serialized) struct AccountUsageReaderTests {
  @Test func claudeReadsThePlanWindowsWithTheUsersSettingsOff() async throws {
    let fake = try FakeCLIs()
    try fake.tool(
      "claude",
      claudeBody(
        claudeAnswer(
          #"{"subscription_type":"max","rate_limits_available":true,"rate_limits":{"limits":[{"kind":"session","#
            + #""group":"session","percent":20,"resets_at":"2026-10-20T07:40:00Z"}]}}"#)))
    let outcome = await AccountUsageReader.readClaude(shell: fake.shell, now: { at })
    guard case .ok(let usage?, let plan) = outcome else {
      Issue.record("not ok: \(outcome)")
      return
    }
    #expect(plan == "max")
    #expect(usage.vendor == .claude && usage.at == at && usage.complete == true)
    #expect(usage.windows.map { [$0.minutes, $0.percent, $0.resetsAt ?? 0] } == [[300, 20, 1_792_482_000_000]])
    // Every word reaches claude as one argument, the empty --setting-sources included.
    #expect(fake.text("claude.argv") == AccountUsageReader.claudeArgs.dropFirst().joined(separator: "\n") + "\n")
    #expect(fake.text("claude.env").isEmpty)
    let shellArgs = fake.text("login-shell.args").split(separator: "\n", omittingEmptySubsequences: false)
    #expect(shellArgs.prefix(3) == ["-l", "-i", "-c"])
    #expect(shellArgs[3].hasPrefix("exec 'claude' '-p' '--input-format' 'stream-json'"))
    #expect(shellArgs[3].contains("'--setting-sources' ''"))
  }

  @Test func claudeGivesUpWithoutPlanLimitsOnAnOlderClaudeOrNone() async throws {
    let fake = try FakeCLIs()
    try fake.tool(
      "claude",
      claudeBody(claudeAnswer(#"{"subscription_type":null,"rate_limits_available":false,"rate_limits":null}"#)))
    #expect(state(await AccountUsageReader.readClaude(shell: fake.shell)) == "no-plan")
    try fake.tool(
      "claude",
      claudeBody(
        #"{"type":"control_response","response":{"subtype":"error","request_id":"usage","#
          + #""error":"Unsupported control request subtype: get_usage"}}"#))
    let old = await AccountUsageReader.readClaude(shell: fake.shell)
    #expect(state(old) == "outdated")
    #expect(detail(old).contains("Unsupported"))
    try FileManager.default.removeItem(atPath: fake.bin + "/claude")
    #expect(state(await AccountUsageReader.readClaude(shell: fake.shell)) == "missing")
    let nowhere = AccountShell(path: fake.dir + "/no-such-shell", environment: [:], directory: fake.dir)
    #expect(state(await AccountUsageReader.readClaude(shell: nowhere)) == "missing")
  }

  @Test func claudeBusyCrashedOrSilentIsAnError() async throws {
    let fake = try FakeCLIs()
    try fake.tool(
      "claude", claudeBody(claudeAnswer(#"{"subscription_type":"pro","rate_limits_available":false}"#)))
    #expect(state(await AccountUsageReader.readClaude(shell: fake.shell)) == "error")
    try fake.tool("claude", "exit 3")
    let crash = await AccountUsageReader.readClaude(shell: fake.shell)
    #expect(state(crash) == "error" && detail(crash).contains("code 3"))
    try fake.tool("claude", "sleep 5")
    let silent = await AccountUsageReader.readClaude(shell: fake.shell, timeoutMs: 300)
    #expect(state(silent) == "error" && detail(silent).contains("in time"))
  }

  @Test func codexReadsKeepsOneAppServerAndPassesOnPushes() async throws {
    let fake = try FakeCLIs()
    try fake.tool("codex", codexBody(reply: #""result":"# + codexResult, login: plusLogin))
    let pushed = Recorder<VendorUsage>()
    let client = CodexAccountClient(shell: fake.shell, onUpdate: pushed.add, now: { at })
    let outcome = await client.read()
    guard case .ok(let usage?, let plan) = outcome else {
      Issue.record("not ok: \(outcome)")
      await client.close()
      return
    }
    #expect(plan == "plus")
    #expect(usage.vendor == .codex && usage.at == at && usage.complete == true)
    #expect(usage.windows.map { [$0.minutes, $0.percent, $0.resetsAt ?? 0] } == [[300, 41, 1_792_420_883_000]])
    #expect(state(await client.read()) == "ok")
    #expect(fake.starts == 1)
    for _ in 0..<50 where pushed.all.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(pushed.all.map { $0.windows.first?.percent } == [42, 42])
    #expect(pushed.all.allSatisfy { $0.complete == false })
    #expect(fake.text("codex.argv") == CodexAccountClient.args.dropFirst().joined(separator: "\n") + "\n")
    #expect(fake.text("codex.env").isEmpty)
    await client.close()
  }

  @Test func codexAsksAnOlderCodexWithoutParams() async throws {
    let fake = try FakeCLIs()
    try fake.tool(
      "codex",
      """
      while IFS= read -r line; do
        id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
        case "$line" in
          *'"initialize"'*) echo "{\\"id\\":$id,\\"result\\":{}}" ;;
          *'"account/read"'*) echo "{\\"id\\":$id,\\"error\\":{\\"code\\":-32600,\\"message\\":\\"Invalid request: unknown variant account/read\\"}}" ;;
          *'excludeResetCreditDetails'*) echo "{\\"id\\":$id,\\"error\\":{\\"code\\":-32600,\\"message\\":\\"Invalid request: invalid type: map, expected unit\\"}}" ;;
          *'account/rateLimits/read'*) echo "{\\"id\\":$id,\\"result\\":\(quoted(codexResult))}" ;;
        esac
      done
      """)
    let client = CodexAccountClient(shell: fake.shell, onUpdate: { _ in })
    let first = await client.read()
    guard case .ok(let usage?, nil) = first else {
      Issue.record("not ok: \(first)")
      await client.close()
      return
    }
    #expect(usage.windows.map(\.percent) == [41])
    #expect(state(await client.read()) == "ok")
    await client.close()
  }

  @Test func codexGivesUpOnLoginsWithoutPlanFiguresAndStartsOverAfterACrash() async throws {
    let denied = #""error":{"code":-32600,"message":"chatgpt authentication required to read rate limits"}"#
    let cases: [(String, String)] = [
      (#""result":{"account":{"type":"apiKey"}}"#, "api-key"),
      (#""result":{"account":null,"requiresOpenaiAuth":true}"#, "signed-out"),
      // A third-party provider: no OpenAI login, and none needed.
      (#""result":{"account":null,"requiresOpenaiAuth":false}"#, "no-plan"),
      // A Codex that does not know account/read: only the rate-limit read's refusal says anything.
      (#""error":{"code":-32601,"message":"method not found"}"#, "no-plan"),
    ]
    for (login, expected) in cases {
      let fake = try FakeCLIs()
      try fake.tool("codex", codexBody(reply: denied, login: login))
      let client = CodexAccountClient(shell: fake.shell, onUpdate: { _ in })
      #expect(state(await client.read()) == expected, "\(login)")
      await client.close()
    }
    let missing = try FakeCLIs()
    let none = CodexAccountClient(shell: missing.shell, onUpdate: { _ in })
    #expect(state(await none.read()) == "missing")
    await none.close()
    let crashing = try FakeCLIs()
    try crashing.tool("codex", "exit 3")
    let flaky = CodexAccountClient(shell: crashing.shell, onUpdate: { _ in })
    let crash = await flaky.read()
    #expect(state(crash) == "error" && detail(crash).contains("code 3"))
    #expect(state(await flaky.read()) == "error")
    #expect(crashing.starts == 2)
    await flaky.close()
  }
}

/// A poller on a hand-driven clock: `advance` runs due timers in order and lets their asks settle.
private final class PollerHarness: Sendable {
  private struct Timer {
    var at: Double
    var id: Int
    var fire: @Sendable () -> Void
  }

  private struct State {
    var now = 1_000_000.0
    var timers: [Timer] = []
    var nextId = 1
    var answers: [PollOutcome]
    var fetches = 0
  }

  private let state: Mutex<State>
  let applied = Recorder<VendorUsage>()
  let shown = Recorder<VendorUsage>()
  let accounts = Recorder<UsageAccount>()
  private let box = Mutex<PlanUsagePoller?>(nil)

  init(_ answers: [PollOutcome]) {
    state = Mutex(State(answers: answers))
    let poller = PlanUsagePoller(
      PlanUsagePollerOptions(
        vendor: .codex,
        fetch: { [unowned self] in
          state.withLock { s in
            s.fetches += 1
            return s.answers.isEmpty ? .ok(usage: codexUsage(10), plan: nil) : s.answers.removeFirst()
          }
        }, apply: applied.add, show: shown.add, account: accounts.add, interval: PlanUsage.codexInterval,
        minRefreshGapMs: 15_000, now: { [unowned self] in state.withLock { $0.now } },
        setTimer: { [unowned self] ms, fire in
          let id = state.withLock { s in
            let id = s.nextId
            s.nextId += 1
            s.timers.append(Timer(at: s.now + ms, id: id, fire: fire))
            return id
          }
          return { [weak self] in self?.state.withLock { $0.timers.removeAll { $0.id == id } } }
        }))
    box.withLock { $0 = poller }
  }

  var poller: PlanUsagePoller { box.withLock { $0! } }
  var fetches: Int { state.withLock { $0.fetches } }
  var pending: [Double] { state.withLock { s in s.timers.sorted { $0.at < $1.at }.map { $0.at - s.now } } }

  func settle() async { await poller.settled() }

  func advance(_ ms: Double) async {
    let end = state.withLock { $0.now + ms }
    while true {
      let due: Timer? = state.withLock { s in
        guard let next = s.timers.min(by: { $0.at < $1.at }), next.at <= end else { return nil }
        s.timers.removeAll { $0.id == next.id }
        s.now = next.at
        return next
      }
      guard let due else { break }
      due.fire()
      await settle()
    }
    state.withLock { $0.now = end }
  }
}

private func percents(_ list: [VendorUsage]) -> [Double?] { list.map { $0.windows.first?.percent } }

@Suite struct PlanUsagePollerTests {
  @Test func doesNothingUntilTheVendorIsUsed() async {
    let h = PollerHarness([])
    await h.advance(60 * 60_000)
    #expect(h.fetches == 0)
    h.poller.start()
    await h.advance(0)
    #expect(h.fetches == 1)
    // Idle: the next poll in 10 minutes.
    #expect(h.pending == [10 * 60_000.0])
  }

  @Test func pollsFasterInUseAndNearTheLimitSlowerOnceIdle() async {
    let h = PollerHarness([
      .ok(usage: codexUsage(10), plan: nil), .ok(usage: codexUsage(80), plan: nil),
      .ok(usage: codexUsage(95), plan: nil),
    ])
    h.poller.nudge()
    await h.advance(0)
    #expect(h.pending == [60_000])
    await h.advance(60_000)
    #expect(h.pending == [30_000])
    await h.advance(30_000)
    #expect(h.pending == [15_000])
    #expect(percents(h.applied.all) == [10, 80, 95])
    // No use for 10 minutes: the first poll after that schedules the next at the idle pace.
    await h.advance(PlanUsagePoller.activeMs)
    #expect(h.pending.count == 1)
    #expect((h.pending.first ?? 0) > 9 * 60_000)
    // In use again: the next poll comes at the active pace from the last one.
    h.poller.nudge()
    #expect((h.pending.first ?? .infinity) <= 60_000)
  }

  @Test func backsOffAndGivesUpOnAnUnsupportedAccountUntilUsedMuchLater() async {
    let h = PollerHarness([
      .error(detail: "boom", retryAfterMs: nil), .error(detail: "429", retryAfterMs: 20 * 60_000.0),
      .unsupported(state: .apiKey, detail: "API key"),
    ])
    h.poller.nudge()
    await h.advance(0)
    #expect(h.pending == [60_000])
    await h.advance(60_000)
    #expect(h.pending == [20 * 60_000.0])
    await h.advance(20 * 60_000)
    #expect(h.pending == [])
    h.poller.nudge()
    h.poller.refresh()
    #expect(h.pending == [])
    await h.advance(PlanUsagePoller.unsupportedRetryMs)
    h.poller.nudge()
    #expect(h.pending == [0])
  }

  @Test func refreshesOnDemandButNotRightAfterAPoll() async {
    let h = PollerHarness([])
    h.poller.start()
    await h.advance(0)
    h.poller.refresh()
    #expect(h.pending == [10 * 60_000.0])
    await h.advance(20_000)
    h.poller.refresh()
    #expect(h.pending == [0])
    await h.advance(0)
    #expect(h.fetches == 2)
  }

  @Test func saysWhatEachAskSaid() async {
    let h = PollerHarness([
      .ok(usage: codexUsage(10), plan: "plus"), .ok(usage: nil, plan: nil),
      .error(detail: "timeout", retryAfterMs: nil),
      .unsupported(state: .signedOut, detail: "signed out"),
    ])
    h.poller.nudge()
    await h.advance(0)
    await h.advance(60_000)
    await h.advance(60_000)
    await h.advance(60_000)
    #expect(
      h.accounts.all.map { a in a.plan.map { "\(a.state.rawValue):\($0)" } ?? a.state.rawValue }
        == ["ok:plus", "no-plan", "error", "signed-out"])
  }

  @Test func theUsagePageAsksAVendorNeverUsedOnceWithoutStartingItsCadence() async {
    let h = PollerHarness([.ok(usage: codexUsage(30), plan: "plus"), .error(detail: "down", retryAfterMs: nil)])
    h.poller.refresh()
    await h.advance(0)
    #expect(h.fetches == 0)
    h.poller.refresh(all: true)
    await h.settle()
    #expect(h.fetches == 1)
    // Shown, not kept: kept usage would start the cadence on the next run.
    #expect(h.shown.all.count == 1)
    #expect(h.applied.all.isEmpty)
    #expect(h.pending == [])
    // Again within the minimum gap: nothing; after it, one more ask — a failure does not start a backoff either.
    h.poller.refresh(all: true)
    await h.settle()
    #expect(h.fetches == 1)
    await h.advance(15_000)
    h.poller.refresh(all: true)
    await h.settle()
    #expect(h.fetches == 2)
    #expect(h.pending == [])
  }

  @Test func aFailedOneOffAskDoesNotHoldBackTheFirstUse() async {
    let h = PollerHarness([
      .error(detail: "claude exited before answering", retryAfterMs: nil), .ok(usage: codexUsage(20), plan: nil),
    ])
    h.poller.refresh(all: true)
    await h.settle()
    #expect(h.accounts.all.map(\.state) == [.error])
    #expect(h.pending == [])
    h.poller.nudge()
    #expect(h.pending.count == 1)
    await h.advance(h.pending.first ?? 0)
    #expect(percents(h.applied.all) == [20])
  }

  @Test func theUsagePageAsksAgainAnAccountWithoutPlanFigures() async {
    let h = PollerHarness([
      .unsupported(state: .signedOut, detail: "signed out"), .ok(usage: codexUsage(20), plan: nil),
    ])
    h.poller.nudge()
    await h.advance(0)
    #expect(h.pending == [])
    h.poller.refresh()
    await h.settle()
    #expect(h.fetches == 1)
    await h.advance(60_000)
    h.poller.refresh(all: true)
    await h.settle()
    #expect(h.fetches == 2)
    #expect(h.accounts.all.map(\.state) == [.signedOut, .ok])
    #expect(h.pending.count == 1)
  }

  @Test func stopsForGood() async {
    let h = PollerHarness([])
    h.poller.start()
    h.poller.stop()
    h.poller.nudge()
    await h.advance(60 * 60_000)
    #expect(h.fetches == 0)
  }
}

/// A fresh data folder for one test, removed when it ends.
private final class DataDir: Sendable {
  let path: String

  init() throws {
    path = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-plan-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  func text(_ name: String) -> String? { try? String(contentsOfFile: path + "/" + name, encoding: .utf8) }
}

@Suite struct PlanUsageStoreTests {
  @Test func keepsTheFiguresAndTheAlertsAcrossRestarts() throws {
    let dir = try DataDir()
    let now = 1_792_413_000_000.0
    let usage = Recorder<VendorUsage>()
    let alerts = Recorder<UsageAlert>()
    let store = PlanUsageStore(directory: dir.path, now: { now }, onUsage: usage.add, onAlert: alerts.add)
    let reading = codexUsage(91, at: now, resetsAt: now + 3_600_000)
    store.update(reading)
    #expect(store.list().map(\.vendor) == [.codex])
    #expect(percents(usage.all) == [91])
    #expect(alerts.all.map(\.level) == [.p90])
    let file = try #require(dir.text(PlanUsageStore.usageFileName))
    #expect(file == PlanUsage.usageFileText(store.list()))
    #expect(dir.text(PlanUsageStore.marksFileName) != nil)
    let mode =
      try FileManager.default.attributesOfItem(atPath: dir.path + "/" + PlanUsageStore.usageFileName)[
        .posixPermissions] as? Int
    #expect(mode == 0o600)
    #expect(
      try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        == [
          PlanUsageStore.usageFileName, PlanUsageStore.marksFileName,
        ].sorted())
    // The same figures again, soon after: nothing new to send.
    store.update(reading)
    #expect(usage.all.count == 1)

    // After a restart: the figures are there, and 90 % is not announced again.
    let again = Recorder<UsageAlert>()
    let restarted = PlanUsageStore(directory: dir.path, now: { now + 60_000 }, onUsage: { _ in }, onAlert: again.add)
    #expect(restarted.list() == store.list())
    restarted.update(codexUsage(92, at: now + 60_000, resetsAt: now + 3_600_000))
    #expect(again.all.isEmpty)
    restarted.update(codexUsage(100, at: now + 60_000, resetsAt: now + 3_600_000))
    #expect(again.all.map(\.level) == [.p100])
  }

  @Test func unreadableFilesStartEmpty() throws {
    let dir = try DataDir()
    try Data("{not json".utf8).write(to: URL(fileURLWithPath: dir.path + "/" + PlanUsageStore.usageFileName))
    let store = PlanUsageStore(directory: dir.path, onUsage: { _ in }, onAlert: { _ in })
    #expect(store.list().isEmpty)
  }
}

@Suite struct PlanUsageServiceTests {
  @Test func keepsSessionReadingsAndShowsAOneOffAsk() async throws {
    let dir = try DataDir()
    let usage = Recorder<VendorUsage>()
    let accounts = Recorder<UsageAccount>()
    let asks = Recorder<CliAgent>()
    let now = 1_792_413_000_000.0
    let claude = SessionMeta.parseClaudeAccountUsage(
      .object([
        "rate_limits": .object([
          "limits": .array([.object(["kind": .string("session"), "group": .string("session"), "percent": .number(12)])])
        ])
      ]), at: now)
    let service = PlanUsageService(
      directory: dir.path,
      events: PlanUsageEvents(usage: usage.add, alert: { _ in }, account: accounts.add, log: { _ in }), now: { now },
      shell: nil,
      fetch: [
        .claude: {
          asks.add(.claude)
          return .ok(usage: claude, plan: "max")
        }
      ])
    service.start()
    var session = codexUsage(30, at: now)
    session.complete = nil
    service.reading(session)
    #expect(service.list().map(\.vendor) == [.codex])
    service.refresh(all: true)
    for _ in 0..<100 where accounts.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(asks.all == [.claude])
    #expect(service.accounts() == [UsageAccount(vendor: .claude, state: .ok, plan: "max", at: now)])
    // Shown to the windows, not kept.
    #expect(usage.all.map(\.vendor) == [.codex, .claude])
    #expect(service.list().map(\.vendor) == [.codex])
    service.stop()
  }
}
