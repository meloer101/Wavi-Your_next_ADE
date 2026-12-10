// Replays Vectors/repo-scripts.json (src/shared/repo-scripts.vectors.test.ts): parsing `.tr/settings.toml`, approvals,
// the repo-scripts.json store and port blocks.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("repo-scripts", as: JSONValue.self).expandingRuns

private func key(_ lang: Lang) -> String { lang == .zh ? "zh" : "en" }

extension RepoScripts {
  init(json: JSONValue?) {
    self.init(
      setup: json?["setup"]?.string, run: json?["run"]?.string, archive: json?["archive"]?.string,
      test: json?["test"]?.string)
  }
}

@Test(arguments: [Lang.zh, .en]) func parseSettingsMatchesTheTS(lang: Lang) {
  for item in vectors[key(lang)]?["parse"]?.array ?? [] {
    let name = item["name"]?.string ?? ""
    let out = RepoScripts.parseSettings(item["toml"]?.string ?? "", lang: lang)
    #expect(out.scripts == RepoScripts(json: item["out"]?["scripts"]), "\(name)")
    #expect(out.problems == item["out"]?["problems"]?.array?.compactMap(\.string), "\(name)")
  }
}

@Test(arguments: [Lang.zh, .en]) func approvalDetailMatchesTheTS(lang: Lang) {
  for item in vectors[key(lang)]?["detail"]?.array ?? [] {
    let out = RepoScripts(json: item["scripts"]).approvalDetail(lang)
    #expect(out.utf16.elementsEqual(item["out"]?.string?.utf16 ?? "".utf16), "\(item["name"]?.string ?? "")")
  }
  let lone = vectors["loneSurrogateDetail"]
  #expect(RepoScripts(json: lone?["scripts"]).approvalDetail(lang) == lone?[key(lang)]?.string)
}

@Test func approvalInputMatchesTheTS() {
  for item in vectors["approvalInput"]?.array ?? [] {
    #expect(RepoScripts(json: item["scripts"]).approvalInput == item["out"]?.string, "\(item["name"]?.string ?? "")")
  }
}

@Test func withApprovalMatchesTheTS() {
  for item in vectors["withApproval"]?.array ?? [] {
    let approved = item["approved"]?.array?.compactMap(\.string)
    let out = RepoScriptsStore.withApproval(approved, item["hash"]?.string ?? "")
    #expect(out == item["out"]?.array?.compactMap(\.string), "\(item["name"]?.string ?? "")")
  }
}

@Test func sanitizeMatchesTheTS() {
  for item in vectors["sanitize"]?.array ?? [] {
    let raw = OrderedJSON.parse(item["raw"]?.string ?? "")
    #expect(RepoScriptsStore.sanitize(raw).fileText == item["out"]?.string, "\(item["name"]?.string ?? "")")
  }
}

@Test func portBlocksMatchTheTS() {
  for item in vectors["ports"]?.array ?? [] {
    let name = item["name"]?.string ?? ""
    let assigned = OrderedJSON.parse(item["assigned"]?.string ?? "")?.object ?? JSONObject()
    let base = item["base"]?.number ?? 0
    let existing = item["existing"]?.array?.compactMap(\.string) ?? []
    #expect(Double(PortBlocks.count(base: base)) == item["count"]?.number, "\(name)")
    let out = PortBlocks.allocate(assigned, path: item["path"]?.string ?? "", base: base) { existing.contains($0) }
    guard let expected = item["out"], expected != .null else {
      #expect(out == nil, "\(name)")
      continue
    }
    #expect(out.map { OrderedJSON.object($0.assigned).stringify() } == expected["assigned"]?.string, "\(name)")
    #expect(out?.index == expected["index"]?.number, "\(name)")
    #expect(out.map { PortBlocks.port(base: base, index: $0.index) } == expected["port"]?.number, "\(name)")
  }
}

private let mainVectors = Vectors.load("repo-scripts-main", as: JSONValue.self)

/// The texts src/main/repo-scripts.ts adds (Vectors/repo-scripts-main.json; the files themselves are read in
/// WaviCoreTests/RepoScriptsServiceTests.swift).
@Test(arguments: [Lang.zh, .en]) func mainTextsMatchTheTS(lang: Lang) {
  let texts = mainVectors[key(lang)]
  for item in texts?["settings"]?.array ?? [] {
    switch item["folder"]?.string {
    case "a-directory": #expect([RepoScripts.notAFile(lang)] == item["out"]?["problems"]?.array?.compactMap(\.string))
    case "too-large": #expect([RepoScripts.tooLarge(lang)] == item["out"]?["problems"]?.array?.compactMap(\.string))
    default: break
    }
  }
  for item in texts?["prompts"]?.array ?? [] {
    let expected = item["prompt"]
    let repo = (expected?["message"]?.string ?? "").contains("my-repo") ? "my-repo" : "plain-folder"
    let prompt = RepoScripts(json: item["scripts"]).approvalPrompt(repo: repo, lang)
    #expect(prompt.message == expected?["message"]?.string)
    #expect(prompt.detail == expected?["detail"]?.string)
    #expect(prompt.confirmLabel == expected?["confirmLabel"]?.string)
    #expect(prompt.cancelLabel == expected?["cancelLabel"]?.string)
  }
}
