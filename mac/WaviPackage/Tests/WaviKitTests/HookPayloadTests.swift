// Replays Vectors/hook-payload.json (src/shared/hook-payload.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct HookPayloadTests {
  static let clips = VectorCase.list("hook-payload", "clip") { v, i in "clip \(i) (\(v["head"]?.int ?? 0))" }
  static let trims = VectorCase.list("hook-payload", "trim") { v, _ in v["name"]?.string ?? "" }
  /// Head and tail cuts inside a surrogate pair: the vectors hold U+FFFD where the TS keeps the lone surrogate.
  static let loneSurrogates = VectorCase.list("hook-payload", "loneSurrogates") { v, _ in v["name"]?.string ?? "" }
  static let tools = VectorCase.list("hook-payload", "isTodoTool") { v, _ in v["tool"]?.string ?? "" }

  @Test(arguments: clips) func clipText(_ c: VectorCase) {
    let v = c.value
    let out = HookPayload.clipText(v["text"]!.string!, head: v["head"]!.int!, tail: v["tail"]!.int!)
    #expect(out == v["out"]!.string!)
  }

  @Test(arguments: loneSurrogates) func loneSurrogateCuts(_ c: VectorCase) {
    let v = c.value
    let out = HookPayload.clipText(v["text"]!.string!, head: v["head"]!.int!, tail: v["tail"]!.int!)
    #expect(out == v["out"]!.string!)
  }

  @Test(arguments: trims) func trimHookPayload(_ c: VectorCase) {
    #expect(HookPayload.trimHookPayload(c.value["payload"] ?? .null) == c.value["out"] ?? .null)
  }

  @Test(arguments: tools) func isTodoTool(_ c: VectorCase) {
    #expect(HookPayload.isTodoTool(c.value["tool"]!.string!) == c.value["out"]!.bool!)
  }
}
