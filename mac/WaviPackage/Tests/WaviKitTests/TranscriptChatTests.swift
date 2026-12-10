// Replays Vectors/transcript-chat.json (src/shared/transcript-chat.vectors.test.ts): the transcript helpers and the
// Claude / Codex transcript parser in both languages.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("transcript-chat", as: JSONValue.self).expandingRuns

private func section(_ name: String) -> [VectorCase] {
  (vectors[name]?.array ?? []).enumerated().map { i, v in
    VectorCase(name: "\(name) \(i): \(v["name"]?.string ?? "")", value: v)
  }
}

@Suite struct TranscriptChatTests {
  @Test(arguments: section("rel")) func rel(_ c: VectorCase) {
    let v = c.value
    #expect(TranscriptChat.rel(v["path"]!.string!, v["cwd"]?.string) == v["out"]!.string!)
  }

  @Test(arguments: section("toolArg")) func toolArg(_ c: VectorCase) {
    let v = c.value
    let input = v["json"]!.parsedText
    for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
      #expect(TranscriptChat.toolArg(v["name"]!.string!, input, cwd: v["cwd"]?.string, lang: lang) == v[key]!.string!)
    }
  }

  @Test(arguments: section("todosOf")) func todosOf(_ c: VectorCase) {
    let v = c.value
    let todos = TranscriptChat.todosOf(v["json"]!.parsedText)
    #expect(OrderedJSON.array(todos.map(\.json)).unordered == v["out"]!)
    #expect(TranscriptChat.todosArg(todos, lang: .zh) == v["zh"]!.string!)
    #expect(TranscriptChat.todosArg(todos, lang: .en) == v["en"]!.string!)
  }

  @Test(arguments: section("toolLabel")) func toolLabel(_ c: VectorCase) {
    #expect(TranscriptChat.toolLabel(c.value["name"]!.string!) == c.value["out"]!.string!)
  }

  @Test(arguments: section("fileDiffs")) func fileDiffs(_ c: VectorCase) {
    let v = c.value
    let files = (v["files"]!.array!).map { f in
      (path: f["path"]!.string!, hunks: (f["hunks"]!.array!).compactMap(DiffHunk.init(vector:)))
    }
    let out = TranscriptChat.fileDiffs(files, budget: v["budget"]?.int ?? ChatLimits.diffLines)
    #expect(OrderedJSON.array(out.map(\.json)).unordered == v["out"]!)
  }

  @Test(arguments: section("hunksOfUnifiedDiff")) func hunksOfUnifiedDiff(_ c: VectorCase) {
    let out = TranscriptChat.hunksOfUnifiedDiff(c.value["diff"]!.string!)
    #expect(OrderedJSON.array(out.map(\.json)).unordered == c.value["out"]!)
  }

  @Test(arguments: section("addedFile")) func addedFile(_ c: VectorCase) {
    #expect(TranscriptChat.addedFile(c.value["text"]!.string!).json.unordered == c.value["out"]!)
  }

  @Test(arguments: section("lineDiff")) func lineDiff(_ c: VectorCase) {
    let out = TranscriptChat.lineDiff(c.value["old"]!.string!, c.value["new"]!.string!)
    #expect(OrderedJSON.array(out.map(\.json)).unordered == c.value["out"]!)
  }

  @Test(arguments: section("diffOf")) func diffOf(_ c: VectorCase) {
    let v = c.value
    let out = TranscriptChat.diffOf(v["json"]!.parsedText, cwd: v["cwd"]?.string)
    #expect((out?.json.unordered ?? .null) == v["out"]!)
  }

  private func image(_ i: InlineImage?) -> JSONValue {
    i.map { .object(["mediaType": .string($0.mediaType), "data": .string($0.data)]) } ?? .null
  }

  @Test(arguments: section("inlineOfDataUrl")) func inlineOfDataUrl(_ c: VectorCase) {
    #expect(image(TranscriptChat.inlineOfDataUrl(c.value["json"]!.parsedText)) == c.value["out"]!)
  }

  @Test(arguments: section("inlineOfBlock")) func inlineOfBlock(_ c: VectorCase) {
    #expect(image(TranscriptChat.inlineOfBlock(c.value["json"]!.parsedText)) == c.value["out"]!)
  }

  @Test(arguments: section("keptImagesOfContent")) func keptImagesOfContent(_ c: VectorCase) {
    let v = c.value
    let out = TranscriptChat.keptImagesOfContent(
      v["json"]!.parsedText, keep: v["keep"] == .bool(true) ? vectorKeep : nil)
    #expect((out.map { OrderedJSON.strings($0).unordered } ?? .null) == v["out"]!)
  }

  @Test(arguments: section("imageFileOf")) func imageFileOf(_ c: VectorCase) {
    #expect(TranscriptChat.imageFileOf(c.value["json"]!.parsedText) == c.value["out"]!.string)
  }

  @Test(arguments: section("mediaTypeOfBase64")) func mediaTypeOfBase64(_ c: VectorCase) {
    #expect(TranscriptChat.mediaTypeOfBase64(c.value["data"]!.string!) == c.value["out"]!.string)
  }

  @Test(arguments: section("parse")) func parse(_ c: VectorCase) {
    let v = c.value
    let agent: CliAgent = v["agent"]!.string! == "claude" ? .claude : .codex
    let lines = v["lines"]!.strings!
    for (lang, key) in [(Lang.zh, "zh"), (.en, v["en"] == nil ? "zh" : "en")] {
      let parser = TranscriptChat.createChatParser(
        agent, lang: lang, now: { 1_700_000_000_000 }, keep: v["keep"] == .bool(true) ? vectorKeep : nil)
      let changed = lines.map { parser.push($0) }
      #expect(changed.map { $0.map { JSONValue.number(Double($0)) } } == v["changed"]!.array!.map { $0.array! })
      let items = parser.items.map(\.json.unordered)
      let expected = v[key]!.array!
      #expect(items.count == expected.count, "\(key)")
      for (i, (got, want)) in zip(items, expected).enumerated() { #expect(got == want, "\(key) item \(i)") }
    }
  }
}
