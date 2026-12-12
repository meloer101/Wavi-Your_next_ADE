// Replays Vectors/terminal-links.json (src/renderer/terminal/terminal-links.vectors.test.ts): the paths the paperclip,
// a paste or a drop puts into a session for every agent, 插入路径到终端's text, and the URLs and path candidates found
// in terminal lines.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("terminal-links", as: JSONValue.self)

private func int(_ value: JSONValue?) -> Int? { value?.number.map { Int($0) } }

@Test func shellEscapeMatchesTheTS() {
  for item in vectors["escape"]?.array ?? [] {
    let path = item["path"]?.string ?? ""
    #expect(TerminalAttachments.shellEscapePath(path) == item["out"]?.string, "\(path)")
    #expect(TerminalAttachments.insertablePath(path) == item["insertable"]?.bool, "\(path)")
  }
}

@Test func attachmentInputMatchesTheTSForEveryAgent() {
  let items = vectors["attachments"]?.array ?? []
  #expect(items.count > 100)
  for item in items {
    let paths = (item["paths"]?.array ?? []).compactMap(\.string)
    let agent = item["agent"]?.string
    let kind: AgentKind? = agent.flatMap { $0 == "shell" ? .shell : CliAgent(rawValue: $0).map(AgentKind.agent) }
    #expect(agent == nil || kind != nil, "unknown agent \(agent ?? "")")
    let out = TerminalAttachments.input(
      paths, style: TerminalAttachments.Style(kind), bracketed: item["bracketed"]?.bool ?? false)
    #expect(out == item["out"]?.string, "\(paths) \(agent ?? "nil")")
  }
}

@Test func insertPathMatchesTheTS() {
  for item in vectors["inserts"]?.array ?? [] {
    let out = TerminalAttachments.pathInput(
      item["path"]?.string ?? "", dir: item["dir"]?.bool ?? false, bracketed: item["bracketed"]?.bool ?? false)
    #expect(out == item["out"]?.string, "\(item["path"]?.string ?? "")")
  }
}

@Test func dragTempAndImageTypesMatchTheTS() {
  for item in vectors["dragTemp"]?.array ?? [] {
    #expect(TerminalAttachments.isDragTempPath(item["path"]?.string ?? "") == item["out"]?.bool)
  }
  for item in vectors["images"]?.array ?? [] {
    #expect(TerminalAttachments.imageExtension(item["mime"]?.string ?? "") == item["out"]?.string)
  }
}

@Test func openableUrlMatchesTheTS() {
  for item in vectors["openable"]?.array ?? [] {
    let text = item["text"]?.string ?? ""
    #expect(TerminalLinks.openableUrl(text) == item["out"]?.string, "\(text.prefix(60))")
  }
}

@Test func urlsAndPathsInLinesMatchTheTS() {
  for item in vectors["lines"]?.array ?? [] {
    let text = item["text"]?.string ?? ""
    let urls = TerminalLinks.urls(in: text)
    let expected = item["urls"]?.array ?? []
    #expect(urls.count == expected.count, "\(text.prefix(60))")
    for (found, want) in zip(urls, expected) {
      #expect(found.start == int(want["start"]) && found.end == int(want["end"]), "\(text.prefix(60))")
      #expect(found.text == want["url"]?.string)
      #expect(TerminalLinks.openableUrl(found.text) == want["open"]?.string)
    }
    let candidates = TerminalLinks.pathCandidates(in: text)
    let wanted = item["candidates"]?.array ?? []
    #expect(candidates.count == wanted.count, "\(text.prefix(60))")
    for (found, want) in zip(candidates, wanted) {
      #expect(found.start == int(want["start"]) && found.end == int(want["end"]), "\(text.prefix(60))")
      #expect(found.path == want["path"]?.string, "\(text.prefix(60))")
      #expect(found.line == int(want["line"]) && found.column == int(want["column"]), "\(text.prefix(60))")
    }
    let resolved: [String?] = (item["resolved"]?.array ?? []).map(\.string)
    let taken = TerminalLinks.resolved(candidates, resolved)
    let takenWanted = item["taken"]?.array ?? []
    #expect(taken.map(\.path) == takenWanted.compactMap { $0["path"]?.string }, "\(text.prefix(60))")
    #expect(taken.map(\.candidate.start) == takenWanted.compactMap { int($0["start"]) })
  }
}

@Test func pathLabelsAndCellTextMatchTheTS() {
  for item in vectors["labels"]?.array ?? [] {
    let out = TerminalLinks.pathLabel(item["path"]?.string ?? "", line: int(item["line"]), column: int(item["column"]))
    #expect(out == item["out"]?.string)
  }
  for item in vectors["cells"]?.array ?? [] {
    let cells = (item["cells"]?.array ?? []).map {
      TerminalLinks.Cell(chars: $0["chars"]?.string ?? "", width: int($0["width"]) ?? 0)
    }
    let out = TerminalLinks.cellText(cells)
    #expect(out.text == item["out"]?["text"]?.string)
    #expect(out.cells == (item["out"]?["cells"]?.array ?? []).compactMap(int))
  }
}
