// Replays Vectors/gui-launch.json (src/main/gui/launch.vectors.test.ts): a GUI session's argv, environment, command,
// exit reason, and the agent-title cleanup.
import Testing

@testable import WaviKit

private func strings(_ value: JSONValue?) -> [String]? {
  guard case .array(let a)? = value else { return nil }
  return a.compactMap(\.string)
}

private func bool(_ value: JSONValue?) -> Bool? {
  if case .bool(let b)? = value { return b }
  return nil
}

private func int(_ value: JSONValue?) -> Int? {
  if case .number(let n)? = value { return Int(n) }
  return nil
}

private func list(_ section: String) -> [VectorCase] {
  VectorCase.list("gui-launch", section) { _, i in "\(section) #\(i)" }
}

struct GuiLaunchTests {
  @Test(arguments: list("argv"))
  func argv(_ c: VectorCase) {
    let i = c.value["input"]!
    let launch = i["launch"]
    let input = GuiArgvInput(
      agent: CliAgent(rawValue: i["agent"]!.string!)!, realCwd: i["realCwd"]!.string!, model: launch?["model"]?.string,
      resumeAt: launch?["resumeAt"]?.string, permission: launch?["permission"]?.string.flatMap(GuiPermission.init),
      plan: bool(launch?["plan"]), effort: launch?["effort"]?.string, resume: i["resume"]?.string,
      piExtensionPath: i["piExtensionPath"]?.string, claudeSettingsPath: i["claudeSettingsPath"]?.string,
      claudeVersion: i["claudeVersion"]?.string, extraArgs: strings(i["extraArgs"]) ?? [])
    #expect(GuiLaunchCommand.argv(input) == strings(c.value["out"]))
  }

  @Test(arguments: list("env"))
  func env(_ c: VectorCase) {
    let agent = CliAgent(rawValue: c.value["agent"]!.string!)!
    let permission = c.value["permission"]?.string.flatMap(GuiPermission.init)
    let want = (c.value["out"]?.array ?? []).map { strings($0)! }
    #expect(GuiLaunchCommand.env(agent, permission: permission).map { [$0.name, $0.value] } == want)
  }

  @Test(arguments: list("command"))
  func command(_ c: VectorCase) {
    let out = GuiLaunchCommand.command(strings(c.value["argv"])!, pathPrefix: c.value["pathPrefix"]?.string)
    #expect(out.command == c.value["out"]?["command"]?.string)
    #expect(out.args == strings(c.value["out"]?["args"]))
  }

  @Test(arguments: list("exitReason"))
  func exitReason(_ c: VectorCase) {
    let e = c.value["exit"]!
    let exit = GuiProcessExit(exitCode: int(e["exitCode"])!, signal: int(e["signal"]), stderr: e["stderr"]!.string!)
    let binary = c.value["binary"]!.string!
    #expect(GuiLaunchCommand.exitReason(exit, binary: binary, lang: .zh) == c.value["zh"]?.string)
    #expect(GuiLaunchCommand.exitReason(exit, binary: binary, lang: .en) == c.value["en"]?.string)
  }

  @Test(arguments: list("cleanTitle"))
  func cleanTitle(_ c: VectorCase) {
    #expect(AgentTitle.clean(c.value["raw"]!.string!) == c.value["out"]?.string)
  }

  @Test func semverOrdersLikeUpdateCheck() throws {
    func v(_ s: String) throws -> Semver { try #require(Semver.parse(s)) }
    #expect(Semver.parse("v1.2.3") == Semver(major: 1, minor: 2, patch: 3, prerelease: []))
    #expect(Semver.parse("0.10.0-beta.2+abc") == Semver(major: 0, minor: 10, patch: 0, prerelease: ["beta", "2"]))
    for bad in ["1.2", "latest", "1.2.3.4", "v1.x.0", ""] { #expect(Semver.parse(bad) == nil) }
    #expect(Semver.compare(try v("0.10.0"), try v("0.9.9")) > 0)
    #expect(Semver.compare(try v("1.0.0"), try v("1.0.0")) == 0)
    #expect(Semver.compare(try v("0.1.0"), try v("0.1.1")) < 0)
    #expect(Semver.compare(try v("1.0.0-rc.1"), try v("1.0.0")) < 0)
    #expect(Semver.compare(try v("1.0.0-rc.2"), try v("1.0.0-rc.10")) < 0)
    #expect(Semver.compare(try v("1.0.0-alpha"), try v("1.0.0-alpha.1")) < 0)
    #expect(Semver.compare(try v("1.0.0-1"), try v("1.0.0-alpha")) < 0)
  }
}
