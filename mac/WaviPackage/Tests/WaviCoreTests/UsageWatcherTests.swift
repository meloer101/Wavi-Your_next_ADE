// The transcript and rollout watchers behind HookRelay (transcript-meter.test.ts, codex-usage.test.ts): real files in a
// temp folder standing in for ~/.claude/projects and $CODEX_HOME, timers on a manual clock. Nothing outside the folder.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private func tempDir() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-usage-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return try FileSystem.realPath(url.path)
}

private func write(_ text: String, to path: String) throws {
  try FileManager.default.createDirectory(
    atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
  try text.write(toFile: path, atomically: false, encoding: .utf8)
}

private func append(_ text: String, to path: String) throws {
  let handle = try #require(FileHandle(forWritingAtPath: path))
  try handle.seekToEnd()
  try handle.write(contentsOf: Data(text.utf8))
  try handle.close()
}

private let meta = #"{"type":"session_meta","payload":{"id":"t","model_provider":"openai","cwd":"/w"}}"#
private func tokenCount(used: Int, total: Int) -> String {
  #"{"timestamp":"2026-12-10T06:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(used),"cached_input_tokens":0,"output_tokens":10,"total_tokens":\#(used)},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":12,"window_minutes":300,"resets_at":1765003600},"secondary":{"used_percent":44,"window_minutes":10080,"resets_at":1765600000}}}}"#
}

private func claudeLine(_ id: String, input: Int, output: Int) -> String {
  #"{"type":"assistant","timestamp":"2026-12-10T06:00:00.000Z","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"#
}

@MainActor
private final class Harness {
  let scheduler = ManualScheduler()
  let relay: HookRelay
  let root: String
  var signals: [HookSignal] = []

  init() throws {
    root = try tempDir()
    relay = HookRelay(
      endpoint: HookEndpointInfo(socketPath: "/tmp/h.sock", token: "t", permissionRelayMs: 125_000), lang: .zh,
      rule: AutoCompactRule(enabled: true),
      dataDirs: AgentDataDirs(claudeProjects: [root + "/claude/projects"], codexHome: root + "/codex"),
      scheduler: scheduler, now: { Date.utcMs(2026, 12, 10, 6, 5) })
    relay.onSignal = { [unowned self] in self.signals.append($0) }
    relay.attach("s1")
  }

  func send(_ event: String, agent: String, transcript: String) {
    let payload = JSONValue.object([
      "hook_event_name": .string(event), "transcript_path": .string(transcript), "session_id": .string("t"),
    ])
    relay.handle(RelayedHook(sessionId: "s1", event: event, agent: agent, payload: payload)) { _, _ in }
  }

  var usage: [VendorUsage] {
    signals.compactMap {
      if case .usage(let u) = $0 { return u }
      return nil
    }
  }

  var events: [AgentEvent] {
    signals.compactMap {
      if case .event(let e) = $0 { return e.event }
      return nil
    }
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }
}

extension Date {
  /// Epoch ms of a UTC wall time; month is 1–12.
  fileprivate static func utcMs(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Double {
    var c = DateComponents()
    (c.year, c.month, c.day, c.hour, c.minute) = (y, m, d, h, min)
    c.timeZone = TimeZone(identifier: "UTC")
    return Calendar(identifier: .gregorian).date(from: c)!.timeIntervalSince1970 * 1000
  }
}

@MainActor
@Suite(.serialized) struct UsageWatcherTests {
  @Test func codexRolloutGivesContextAndPlanUsageAfterItsHooks() async throws {
    let h = try Harness()
    let rollout = h.root + "/codex/sessions/2026/12/10/rollout-x.jsonl"
    try write([meta, tokenCount(used: 120_000, total: 120_000)].joined(separator: "\n") + "\n", to: rollout)
    h.send("Stop", agent: "codex", transcript: rollout)
    #expect(h.usage.isEmpty)
    h.scheduler.advance(300)
    await h.relay.watchersSettled()
    let usage = try #require(h.usage.last)
    #expect(usage.vendor == .codex)
    #expect(usage.windows.map(\.minutes) == [300, 10080])
    #expect(usage.windows.map(\.percent) == [12, 44])
    let context = h.events.compactMap { event -> ContextUsage? in
      if case .context(let c) = event { return c }
      return nil
    }.last
    #expect(context?.usedTokens == 120_000)
    #expect(context?.windowTokens == 258_400)
    // On the ChatGPT plan: nothing to say about billing.
    #expect(!h.events.contains { if case .billing = $0 { true } else { false } })
  }

  @Test func aCustomProviderIsOffThePlanAndItsUsageIsNotTheAccounts() async throws {
    let h = try Harness()
    let rollout = h.root + "/codex/sessions/rollout-y.jsonl"
    let custom = meta.replacingOccurrences(of: "openai", with: "cc-switch")
    try write([custom, tokenCount(used: 5_000, total: 5_000)].joined(separator: "\n") + "\n", to: rollout)
    h.send("UserPromptSubmit", agent: "codex", transcript: rollout)
    // Both reads after the hook (300 ms and 2 s), each finished before the next starts as their spacing allows.
    h.scheduler.advance(300)
    await h.relay.watchersSettled()
    h.scheduler.advance(1_700)
    await h.relay.watchersSettled()
    #expect(h.events.contains(.billing(plan: false)))
    #expect(h.usage.isEmpty)
  }

  @Test func aRolloutOutsideCodexHomeIsNotRead() async throws {
    let h = try Harness()
    let rollout = h.root + "/elsewhere/rollout-z.jsonl"
    try write([meta, tokenCount(used: 5_000, total: 5_000)].joined(separator: "\n") + "\n", to: rollout)
    h.send("Stop", agent: "codex", transcript: rollout)
    h.scheduler.advance(2_000)
    await h.relay.watchersSettled()
    // Only the Stop hook's own event.
    #expect(h.events == [.stop(message: nil, workflows: nil)])
  }

  @Test func claudeSpendIsReadIncrementallyAndCountsEachMessageOnce() async throws {
    let h = try Harness()
    let transcript = h.root + "/claude/projects/-w/abc.jsonl"
    try write(
      claudeLine("m1", input: 100, output: 10) + "\n" + claudeLine("m1", input: 100, output: 20), to: transcript)
    h.send("Stop", agent: "claude", transcript: transcript)
    #expect(h.relay.transcriptSource("s1")?.path == transcript)
    #expect(h.relay.transcriptSource("s1")?.agent == .claude)
    // The second line has no newline yet: only the first counts.
    var spend = await h.relay.spend(.claude, since: 0)
    #expect(spend == [SessionSpend(sessionId: "s1", tokens: 150)])
    try append("\n" + claudeLine("m2", input: 1, output: 1) + "\n", to: transcript)
    spend = await h.relay.spend(.claude, since: 0)
    // m1 grew to 20 output tokens (+10 × 5), m2 is 1 + 1 × 5.
    #expect(spend == [SessionSpend(sessionId: "s1", tokens: 206)])
    #expect(await h.relay.spend(.codex, since: 0) == [])
  }

  @Test func anOffPlanSessionHasNoShareAndAClosedOneKeepsItsSpend() async throws {
    let h = try Harness()
    let transcript = h.root + "/claude/projects/-w/def.jsonl"
    try write(claudeLine("m1", input: 10, output: 0) + "\n", to: transcript)
    h.send("Stop", agent: "claude", transcript: transcript)
    h.relay.handle(
      RelayedHook(sessionId: "s1", event: "AgentBilling", agent: "claude", payload: .object(["plan": .bool(false)]))
    ) { _, _ in }
    #expect(await h.relay.spend(.claude, since: 0) == [])
    h.relay.handle(
      RelayedHook(sessionId: "s1", event: "AgentBilling", agent: "claude", payload: .object(["plan": .bool(true)]))
    ) { _, _ in }
    #expect(await h.relay.spend(.claude, since: 0) == [SessionSpend(sessionId: "s1", tokens: 10)])
    h.relay.detach("s1")
    #expect(h.relay.transcriptSource("s1") == nil)
    #expect(await h.relay.spend(.claude, since: 0) == [SessionSpend(sessionId: "s1", tokens: 10)])
  }
}
