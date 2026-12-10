// Replays Vectors/panel-terminal.json (src/shared/panel-terminal.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct PanelTerminalIdTests {
  static let file = "panel-terminal"
  static let makes = VectorCase.list(file, "make") { v, _ in "\(v["worktreeId"]?.string ?? "") \(v["n"]?.int ?? 0)" }
  static let parses = VectorCase.list(file, "parse") { v, i in "parse \(i) '\(v["id"]?.string ?? "")'" }
  static let ofs = VectorCase.list(file, "of") { _, i in "of \(i)" }
  static let nexts = VectorCase.list(file, "next") { _, i in "next \(i)" }

  @Test(arguments: makes) func make(_ c: VectorCase) {
    #expect(PanelTerminalId.make(c.value["worktreeId"]!.string!, c.value["n"]!.int!) == c.value["out"]!.string!)
  }

  @Test(arguments: parses) func parse(_ c: VectorCase) {
    let id = c.value["id"]!.string!
    let ref = PanelTerminalId.parse(id)
    let expected: JSONValue =
      ref.map { .object(["worktreeId": .string($0.worktreeId), "n": .number(Double($0.n))]) } ?? .null
    #expect(expected == c.value["out"]!)
    if let ref, let worktreeId = c.value["out"]?["worktreeId"]?.string {
      #expect(ref.worktreeId.jsEquals(worktreeId))
    }
    #expect(PanelTerminalId.isPanel(id) == c.value["isPanel"]!.bool!)
  }

  @Test(arguments: ofs) func of(_ c: VectorCase) {
    let out = PanelTerminalId.of(c.value["ids"]!.strings!, worktreeId: c.value["worktreeId"]!.string!)
    #expect(out == c.value["out"]!.strings!)
  }

  @Test(arguments: nexts) func next(_ c: VectorCase) {
    let out = PanelTerminalId.nextNumber(c.value["ids"]!.strings!, worktreeId: c.value["worktreeId"]!.string!)
    #expect(out == c.value["out"]!.int!)
  }
}
