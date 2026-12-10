// Replays Vectors/transcript-chat.json (src/shared/transcript-chat.vectors.test.ts): the phone's chat view of a Claude
// or Codex transcript (PRD F22). Items are compared as JSON values: the TS key order depends on which spread added a
// field, and the phone reads them by key.
import Foundation
import Testing

@testable import WaviKit

/// The vectors' `keep`: PNG and JPEG kept under /tmp/kept, other types not kept.
private let keep: KeepImage = { image in
  guard image.mediaType == "image/png" || image.mediaType == "image/jpeg" else { return nil }
  return "/tmp/kept/\(image.mediaType.replacingOccurrences(of: "/", with: "-"))-\(image.data.jsSlice(0, 8))"
}

/// Key order aside.
private func unordered(_ v: OrderedJSON?) -> JSONValue {
  switch v ?? .null {
  case .null: .null
  case .bool(let b): .bool(b)
  case .number(let n): .number(n)
  case .string(let s): .string(s)
  case .array(let a): .array(a.map { unordered($0) })
  case .object(let o): .object(Dictionary(uniqueKeysWithValues: o.entries.map { ($0.key, unordered($0.value)) }))
  }
}

private func hunk(_ v: OrderedJSON) -> DiffHunk {
  DiffHunk(
    oldStart: v.object?["oldStart"]?.number ?? 0, newStart: v.object?["newStart"]?.number ?? 0,
    lines: (v.object?["lines"]?.array ?? []).compactMap(\.string))
}

private func hunksJSON(_ hunks: [DiffHunk]) -> JSONValue { unordered(.array(hunks.map(\.json))) }

@Test(
  arguments: OrderedCase.list("transcript-chat", "sessions") + OrderedCase.list("transcript-chat", "loneSurrogates"))
private func session(_ c: OrderedCase) throws {
  let agent: CliAgent = c["agent"]?.string == "claude" ? .claude : .codex
  let lines = try #require(c["lines"]?.array).compactMap(\.string)
  for lang in [Lang.zh, .en] {
    var parser = ChatParser(agent: agent, lang: lang, now: { 0 }, keep: c["keep"] == .bool(true) ? keep : nil)
    let changed = lines.map { parser.push($0) }
    #expect(unordered(.array(changed.map { .array($0.map { .number(Double($0)) }) })) == unordered(c["changed"]))
    #expect(unordered(.array(parser.items.map(\.json))) == unordered(c[lang == .zh ? "zh" : "en"]), "\(lang)")
  }
}

@Test(arguments: OrderedCase.list("transcript-chat", "toolArgs"))
private func toolArg(_ c: OrderedCase) throws {
  let name = try #require(c["name"]?.string)
  #expect(TranscriptChat.toolArg(name, c["input"], cwd: c["cwd"]?.string, lang: .zh) == c["zh"]?.string)
  #expect(TranscriptChat.toolArg(name, c["input"], cwd: c["cwd"]?.string, lang: .en) == c["en"]?.string)
}

@Test(arguments: OrderedCase.list("transcript-chat", "toolLabels"))
private func toolLabel(_ c: OrderedCase) throws {
  #expect(TranscriptChat.toolLabel(try #require(c["name"]?.string)) == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("transcript-chat", "todos"))
private func todos(_ c: OrderedCase) {
  #expect(unordered(.array(TranscriptChat.todosOf(c["input"]).map(\.json))) == unordered(c["out"]))
}

@Test(arguments: OrderedCase.list("transcript-chat", "fileDiffs"))
private func fileDiffs(_ c: OrderedCase) throws {
  let files = try #require(c["files"]?.array).map { f in
    (path: f.object?["path"]?.string ?? "", hunks: (f.object?["hunks"]?.array ?? []).map(hunk))
  }
  let out = TranscriptChat.fileDiffs(files, budget: Int(try #require(c["budget"]?.number)))
  #expect(unordered(.array(out.map(\.json))) == unordered(c["out"]))
}

@Test(arguments: OrderedCase.list("transcript-chat", "unifiedDiffs"))
private func unifiedDiff(_ c: OrderedCase) throws {
  #expect(hunksJSON(TranscriptChat.hunksOfUnifiedDiff(try #require(c["diff"]?.string))) == unordered(c["out"]))
}

@Test(arguments: OrderedCase.list("transcript-chat", "addedFiles"))
private func addedFile(_ c: OrderedCase) throws {
  #expect(unordered(TranscriptChat.addedFile(try #require(c["text"]?.string)).json) == unordered(c["out"]))
}

@Test(arguments: OrderedCase.list("transcript-chat", "lineDiffs"))
private func lineDiff(_ c: OrderedCase) throws {
  let out = TranscriptChat.lineDiff(try #require(c["old"]?.string), try #require(c["new"]?.string))
  #expect(hunksJSON(out) == unordered(c["out"]))
}

@Test(arguments: OrderedCase.list("transcript-chat", "imageFiles"))
private func imageFile(_ c: OrderedCase) {
  #expect(TranscriptChat.imageFileOf(c["path"]) == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("transcript-chat", "mediaTypes"))
private func mediaType(_ c: OrderedCase) throws {
  #expect(TranscriptChat.mediaTypeOfBase64(try #require(c["data"]?.string)) == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("transcript-chat", "blocks"))
private func inlineBlock(_ c: OrderedCase) {
  let out = TranscriptChat.inlineOfBlock(c["block"] ?? .null)
  #expect(out?.mediaType == c["out"]?.object?["mediaType"]?.string)
  #expect(out?.data == c["out"]?.object?["data"]?.string)
}

@Test(arguments: OrderedCase.list("transcript-chat", "rels"))
private func rel(_ c: OrderedCase) throws {
  #expect(TranscriptChat.rel(try #require(c["path"]?.string), c["cwd"]?.string) == c["out"]?.string)
}
