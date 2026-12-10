// GuiCatalogProbe against small fake agents (shell scripts in a temporary folder), one per probe kind: what each
// sends and how its answer becomes a catalog, the failure texts, the 5-minute keep and one probe per agent at a time.
import Darwin
import Foundation
import Testing
import WaviKit

@testable import WaviCore

/// Answers the models request (after a line that is not JSON and another request's answer).
private let claudeScript = #"""
  while IFS= read -r line; do
    case "$line" in
      *'"wavi-models"'*'"initialize"'*)
        echo 'not json'
        echo '{"type":"control_response","response":{"subtype":"success","request_id":"other","response":{}}}'
        echo '{"type":"control_response","response":{"subtype":"success","request_id":"wavi-models","response":{"models":[{"value":"default","displayName":"Default (recommended)","resolvedModel":"claude-opus-fake"},{"value":"opus","displayName":"Opus","resolvedModel":"claude-opus-fake"},{"value":"haiku","displayName":"Haiku"}]}}}' ;;
    esac
  done
  """#

/// Answers `initialize` only after it, and `model/list` only after `initialized`.
private let codexScript = #"""
  ready=
  while IFS= read -r line; do
    case "$line" in
      *'"method":"initialize"'*) echo '{"id":1,"result":{"userAgent":"fake"}}' ;;
      *'"method":"initialized"'*) ready=1 ;;
      *'"model/list"'*) [ -n "$ready" ] && echo '{"id":2,"result":{"data":[{"id":"gpt-a","displayName":"GPT A"},{"id":"gpt-b","displayName":"GPT B","isDefault":true},{"id":"h","hidden":true}]}}' ;;
    esac
  done
  """#

private let grokScript = #"""
  while IFS= read -r line; do
    case "$line" in
      *'"jsonrpc":"2.0"'*'"initialize"'*) echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"_meta":{"modelState":{"currentModelId":"grok-4.7","availableModels":[{"modelId":"grok-4.7","name":"Grok 4.7"},{"modelId":"grok-4.6"}]}}}}' ;;
    esac
  done
  """#

private let grokEmptyScript = #"""
  while IFS= read -r line; do echo '{"jsonrpc":"2.0","id":1,"result":{}}'; done
  """#

private let cursorScript = #"""
  [ "$1" = models ] || exit 9
  printf 'Available models\n\nauto - Auto (default)\nsonnet-4.6 - Sonnet 4.6 (current)\n\nTip: use --model\n'
  """#

/// Both requests first, then the answers in the other order (the probe waits for both together).
private let piScript = #"""
  IFS= read -r first
  IFS= read -r second
  case "$first$second" in
    *get_available_models*get_state*)
      echo '{"id":"state","type":"response","command":"get_state","success":true,"data":{"model":{"provider":"deepseek","id":"deepseek-v4-pro"}}}'
      echo '{"id":"models","type":"response","command":"get_available_models","success":true,"data":{"models":[{"provider":"deepseek","id":"deepseek-v4-flash"},{"provider":"deepseek","id":"deepseek-v4-pro","name":"DeepSeek V4 Pro"}]}}' ;;
  esac
  while IFS= read -r line; do :; done
  """#

private let silentScript = #"""
  while IFS= read -r line; do :; done
  """#

private let exitScript = "echo 'Error: not logged in' >&2; exit 3\n"

@MainActor
private final class ProbeHarness {
  let scripts: Scripts
  let script: String
  var spawned: [(command: String, args: [String], env: [String: String], cwd: String)] = []
  var located: [(CliAgent, String)] = []
  var installed = true
  var clock = 1000.0
  var probe: GuiCatalogProbe!

  init(_ body: String, timeoutMs: Int = 10_000, lang: Lang = .zh, loginPath: String? = "/login/bin:/usr/bin:/bin")
    throws
  {
    scripts = try Scripts()
    script = try scripts.write("agent.sh", body)
    probe = GuiCatalogProbe(
      loginPath: { loginPath },
      binaryPath: { [unowned self] agent, path in
        self.located.append((agent, path))
        return self.installed ? "/opt/fake/\(agent.spec.binary)" : nil
      },
      env: ["PATH": "/app/bin", "HOME": NSHomeDirectory()], lang: lang, cwd: NSTemporaryDirectory(),
      timeoutMs: timeoutMs, now: { [unowned self] in self.clock },
      spawn: { [unowned self] command, args, env, cwd, handlers in
        self.spawned.append((command, args, env, cwd))
        // Run as `/bin/sh <script>`: a new executable's first exec waits for the system's policy check.
        return try AgentProcess(
          executable: "/bin/sh", args: [self.script] + args, env: ["PATH": "/usr/bin:/bin"], cwd: cwd,
          handlers: handlers, killGraceMs: 300)
      })
  }

}

private func catalog(_ models: [(String, String)], _ current: String?) -> GuiCatalogResult {
  .ok(GuiModelCatalog(models: models.map { GuiConfigValue(value: $0.0, label: $0.1) }, current: current))
}

@MainActor
struct GuiCatalogProbeTests {
  @Test func claudeAnswersItsInitializeModelsWithoutDefault() async throws {
    let h = try ProbeHarness(claudeScript)
    #expect(await h.probe.models(.claude) == catalog([("opus", "Opus"), ("haiku", "Haiku")], "opus"))
    let run = try #require(h.spawned.first)
    #expect(run.command == "/opt/fake/claude")
    #expect(run.args == ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"])
    // The login PATH, found by the caller, replaces the app's; Claude is told who asks.
    #expect(run.env["PATH"] == "/login/bin:/usr/bin:/bin")
    #expect(run.env["CLAUDE_CODE_ENTRYPOINT"] == "wavi")
    #expect(run.env["HOME"] == NSHomeDirectory())
    #expect(h.located.map(\.1) == ["/login/bin:/usr/bin:/bin"])
  }

  @Test func codexAnswersModelListAfterTheHandshake() async throws {
    let h = try ProbeHarness(codexScript)
    #expect(await h.probe.models(.codex) == catalog([("gpt-a", "GPT A"), ("gpt-b", "GPT B")], "gpt-b"))
    #expect(h.spawned.first?.args == ["-c", "check_for_update_on_startup=false", "app-server"])
    #expect(h.spawned.first?.env["CLAUDE_CODE_ENTRYPOINT"] == nil)
  }

  @Test func grokAnswersItsAcpInitializeModelState() async throws {
    let h = try ProbeHarness(grokScript)
    #expect(await h.probe.models(.grok) == catalog([("grok-4.7", "Grok 4.7"), ("grok-4.6", "grok-4.6")], "grok-4.7"))
    #expect(h.spawned.first?.args == ["agent", "stdio"])
  }

  @Test func cursorAnswersOnStdout() async throws {
    let h = try ProbeHarness(cursorScript)
    #expect(await h.probe.models(.cursor) == catalog([("auto", "Auto"), ("sonnet-4.6", "Sonnet 4.6")], "sonnet-4.6"))
    #expect(h.spawned.first?.args == ["models"])
  }

  @Test func piAnswersBothRequestsInEitherOrder() async throws {
    let h = try ProbeHarness(piScript)
    let expected = catalog(
      [("deepseek/deepseek-v4-flash", "deepseek-v4-flash"), ("deepseek/deepseek-v4-pro", "DeepSeek V4 Pro")],
      "deepseek/deepseek-v4-pro")
    #expect(await h.probe.models(.pi) == expected)
    #expect(h.spawned.first?.args == ["--mode", "rpc", "--no-session", "--offline"])
  }

  @Test func otherAgentsAreNotAsked() async throws {
    let h = try ProbeHarness(silentScript)
    for agent in CliAgent.allCases where !GuiCatalog.agents.contains(agent) {
      #expect(await h.probe.models(agent) == .unsupported)
    }
    #expect(h.spawned.isEmpty)
  }

  @Test func saysWhyItCouldNotList() async throws {
    let h = try ProbeHarness(exitScript)
    #expect(await h.probe.models(.claude) == .failed(reason: "退出了（退出码 3）"))
    let slow = try ProbeHarness(silentScript, timeoutMs: 300)
    #expect(await slow.probe.models(.codex) == .failed(reason: "没有在 15 秒内回答"))
    let quiet = try ProbeHarness(silentScript, timeoutMs: 300, lang: .en)
    #expect(await quiet.probe.models(.cursor) == .failed(reason: "Didn't answer within 15 seconds"))
    let empty = try ProbeHarness(grokEmptyScript)
    #expect(await empty.probe.models(.grok) == .failed(reason: "没有列出模型"))
    let missing = try ProbeHarness(silentScript)
    missing.installed = false
    #expect(await missing.probe.models(.cursor) == .failed(reason: "没有找到 cursor-agent"))
    #expect(missing.spawned.isEmpty)
  }

  @Test func aBinaryThatCannotStartSaysWhy() async throws {
    let probe = GuiCatalogProbe(
      loginPath: { nil }, binaryPath: { _, _ in "/nonexistent/claude" }, env: ["PATH": "/usr/bin:/bin"], lang: .zh)
    #expect(await probe.models(.claude) == .failed(reason: "No such file or directory"))
  }

  @Test func withoutALoginPathTheAppsPathIsUsed() async throws {
    let h = try ProbeHarness(grokScript, loginPath: nil)
    _ = await h.probe.models(.grok)
    #expect(h.located.map(\.1) == ["/app/bin"])
    #expect(h.spawned.first?.env["PATH"] == "/app/bin")
  }

  @Test func keepsAnAnswerFiveMinutesAndAFailureNotAtAll() async throws {
    let h = try ProbeHarness(grokScript)
    _ = await h.probe.models(.grok)
    h.clock += Double(GuiCatalogProbe.keepMs - 1)
    #expect(await h.probe.models(.grok) == catalog([("grok-4.7", "Grok 4.7"), ("grok-4.6", "grok-4.6")], "grok-4.7"))
    #expect(h.spawned.count == 1)
    h.clock += 1
    _ = await h.probe.models(.grok)
    #expect(h.spawned.count == 2)

    let failing = try ProbeHarness(exitScript)
    _ = await failing.probe.models(.pi)
    _ = await failing.probe.models(.pi)
    #expect(failing.spawned.count == 2)
  }

  @Test func asksOncePerAgentAtATime() async throws {
    let h = try ProbeHarness(grokScript)
    async let a = h.probe.models(.grok)
    async let b = h.probe.models(.grok)
    let (first, second) = await (a, b)
    #expect(first == second)
    #expect(h.spawned.count == 1)
  }
}
