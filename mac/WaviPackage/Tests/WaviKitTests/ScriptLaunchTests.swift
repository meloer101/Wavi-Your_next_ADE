// Replays Vectors/script-launch.json (src/shared/script-launch.vectors.test.ts): the shell text of repository scripts,
// their OSC markers and the captured output's tail.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("script-launch", as: JSONValue.self).expandingRuns

@Test func constantsMatchTheTS() {
  #expect(Double(ScriptLaunch.markerOsc) == vectors["markerOsc"]?.number)
  #expect(Double(ScriptLaunch.maxOutput) == vectors["maxOutput"]?.number)
}

@Test(arguments: [Lang.zh, .en]) func setupCommandMatchesTheTS(lang: Lang) {
  for item in vectors[lang == .zh ? "zh" : "en"]?.array ?? [] {
    let out = ScriptLaunch.setupCommand(item["script"]?.string ?? "", lang: lang)
    #expect(out.utf16.elementsEqual(item["setupCommand"]?.string?.utf16 ?? "".utf16), "\(item["script"]?.string ?? "")")
  }
}

@Test func runShellArgsMatchTheTS() {
  for item in vectors["runShellArgs"]?.array ?? [] {
    let out = ScriptLaunch.runShellArgs(item["script"]?.string ?? "")
    let expected = item["out"]?.array?.compactMap(\.string) ?? []
    #expect(out.count == expected.count && zip(out, expected).allSatisfy { $0.utf16.elementsEqual($1.utf16) })
  }
}

@Test func parseMarkerMatchesTheTS() {
  for item in vectors["markers"]?.array ?? [] {
    let expected: ScriptLaunch.Marker? =
      switch item["out"]?["type"]?.string {
      case "setup-done": .setupDone
      case "setup-exit": .setupExit(code: Int(item["out"]?["code"]?.number ?? -1))
      default: nil
      }
    #expect(ScriptLaunch.parseMarker(item["payload"]?.string ?? "") == expected, "\(item["payload"]?.string ?? "")")
  }
}

@Test func appendOutputMatchesTheTS() {
  for section in ["outputs", "loneSurrogateOutputs"] {
    for item in vectors[section]?.array ?? [] {
      let out = ScriptLaunch.appendOutput(item["current"]?.string ?? "", item["chunk"]?.string ?? "")
      #expect(out.utf16.elementsEqual(item["out"]?.string?.utf16 ?? "".utf16), "\(item["name"]?.string ?? "")")
    }
  }
}
