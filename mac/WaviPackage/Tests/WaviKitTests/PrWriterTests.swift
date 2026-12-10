// Replays Vectors/ship-writer.json (src/shared/ship-writer.vectors.test.ts): AI 写's request validation, prompt in both
// languages, argv and schema, reading the answer, the fallback message, and background-review's structuredCandidates
// and untrackedFileDiff. The runs with git and a fake agent are GhScenarioTests'.
import Testing

@testable import WaviKit

extension WriteRequest {
  /// The TS object (`pendingMessage` only when set).
  var json: JSONValue {
    var o: [String: JSONValue] = [
      "root": .string(root), "worktree": .string(worktree), "kind": .string(kind.rawValue),
      "agent": .string(agent.rawValue), "paths": .array(paths.map(JSONValue.string)),
    ]
    if let pendingMessage { o["pendingMessage"] = .string(pendingMessage) }
    return .object(o)
  }
}

extension WriteResult {
  /// `{ok: true, message}` / `{ok: true, title, body}` / `{ok: false}`, as parseWriterOutput gives it.
  var json: JSONValue {
    switch self {
    case .commit(let message): .object(["ok": .bool(true), "message": .string(message)])
    case .pr(let title, let body): .object(["ok": .bool(true), "title": .string(title), "body": .string(body)])
    case .failed: .object(["ok": .bool(false)])
    }
  }
}

@Suite struct PrWriterTests {
  static let file = "ship-writer"
  static func numbered(_ section: String) -> [VectorCase] {
    VectorCase.list(file, section) { _, i in "\(section) \(i)" }
  }

  static func both(_ c: VectorCase, _ body: (Lang) -> String) {
    #expect(body(.zh) == c.value["out"]!["zh"]!.string!, "zh")
    #expect(body(.en) == c.value["out"]!["en"]!.string!, "en")
  }

  @Test func constants() {
    #expect(
      PrWriterRules.diffChars == Vectors.load(Self.file, as: JSONValue.self)["constants"]!["WRITER_DIFF_CHARS"]!.int)
  }

  @Test(arguments: numbered("parseWriteRequest")) func parseWriteRequest(_ c: VectorCase) {
    #expect(PrWriterRules.parseWriteRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: numbered("parseWriteRequestCount")) func parseWriteRequestCount(_ c: VectorCase) {
    let raw = JSONValue.object([
      "root": .string("/r"), "worktree": .string("/r/w"), "kind": .string("commit"), "agent": .string("claude"),
      "paths": .array(Array(repeating: .string("a"), count: c.value["count"]!.int!)),
    ])
    let out = PrWriterRules.parseWriteRequest(raw).map { JSONValue.array($0.paths.map(JSONValue.string)) } ?? .null
    #expect(out == c.value["out"]!)
  }

  @Test(arguments: numbered("fallbackMessage")) func fallbackMessage(_ c: VectorCase) {
    let paths = c.value["paths"]!.strings!
    Self.both(c) { PrWriterRules.fallbackMessage(paths, lang: $0) }
    #expect(PrWriterRules.commitMessageOr(.commit(message: "fix: a"), paths: paths, lang: .zh) == "fix: a")
    #expect(PrWriterRules.commitMessageOr(.failed, paths: paths, lang: .en) == c.value["out"]!["en"]!.string!)
  }

  @Test(arguments: numbered("writerFor")) func writerFor(_ c: VectorCase) {
    let s = c.value["settings"]!
    let settings = AppSettings.Pr(
      evidence: true, writer: AppSettings.Writer(rawValue: s["writer"]!.string!)!,
      writerClaudeModel: s["writerClaudeModel"]!.string!, writerCodexModel: s["writerCodexModel"]!.string!,
      writeOnOpen: false)
    let got = PrWriterRules.writerFor(settings, sessionAgent: c.value["session"]!.string.flatMap(CliAgent.init))
    #expect(
      JSONValue.object(["agent": .string(got.agent.rawValue), "model": .string(got.model)]) == c.value["out"]!)
  }

  @Test(arguments: numbered("clipDiff")) func clipDiff(_ c: VectorCase) {
    let diff = c.value["diff"]!.string!
    let budget = c.value["budget"]!.int!
    Self.both(c) { PrWriterRules.clipDiff(diff, budget: budget, lang: $0) }
  }

  @Test(arguments: numbered("commitConventions")) func commitConventions(_ c: VectorCase) {
    #expect(PrWriterRules.commitConventions(c.value["text"]!.string!) == c.value["out"]!.string!)
  }

  @Test(arguments: numbered("writerPrompt")) func writerPrompt(_ c: VectorCase) {
    let m = c.value["material"]!
    let material = WriterMaterial(
      diff: m["diff"]!.string!, recentSubjects: m["recentSubjects"]!.strings!, subjects: m["subjects"]?.strings,
      diffstat: m["diffstat"]?.string, template: m["template"]?.string, conventions: m["conventions"]?.string)
    let kind = WriterKind(rawValue: c.value["kind"]!.string!)!
    Self.both(c) { PrWriterRules.writerPrompt(kind, material, lang: $0) }
  }

  @Test(arguments: numbered("schemaFor")) func schemaFor(_ c: VectorCase) {
    #expect(PrWriterRules.schema(WriterKind(rawValue: c.value["kind"]!.string!)!) == c.value["out"]!.string!)
  }

  @Test(arguments: numbered("writerArgv")) func writerArgv(_ c: VectorCase) {
    let argv = PrWriterRules.writerArgv(
      agent: CliAgent(rawValue: c.value["agent"]!.string!)!, kind: WriterKind(rawValue: c.value["kind"]!.string!)!,
      model: c.value["model"]!.string!, schemaPath: "/t/schema.json", outputPath: "/t/out.json")
    #expect(argv == c.value["out"]!.strings!)
  }

  @Test(arguments: numbered("parseWriterOutput")) func parseWriterOutput(_ c: VectorCase) {
    let kind = WriterKind(rawValue: c.value["kind"]!.string!)!
    #expect(PrWriterRules.parseWriterOutput(kind, c.value["raw"]!.string!).json == c.value["out"]!)
  }

  @Test(arguments: numbered("structuredCandidates")) func structuredCandidates(_ c: VectorCase) {
    let got = PrWriterRules.structuredCandidates(c.value["raw"]!.string!)
    let want = c.value["out"]!
    #expect(got.candidates.map { $0.stringify() } == want["candidates"]!.strings!)
    #expect(got.costUsd == want["costUsd"]?.number)
    #expect(got.durationMs == want["durationMs"]?.number)
    #expect(got.error == want["error"]?.string)
  }

  @Test(arguments: numbered("untrackedFileDiff")) func untrackedFileDiff(_ c: VectorCase) {
    let out = PrWriterRules.untrackedFileDiff(path: c.value["path"]!.string!, content: c.value["content"]!.string!)
    #expect(out == c.value["out"]!.string!)
  }
}
