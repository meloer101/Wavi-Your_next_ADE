// Replays Vectors/gui-history.json (src/main/gui/history.vectors.test.ts): the agents' data folders from the
// environment, which hook transcript paths are Claude's, and Pi's sessions folder and folder names.
import Testing

@testable import WaviKit

private func env(_ value: JSONValue?) -> [String: String] {
  guard case .object(let o)? = value else { return [:] }
  return o.compactMapValues(\.string)
}

private func dirs(_ value: JSONValue) -> AgentDataDirs {
  AgentDataDirs(
    claudeProjects: (value["claudeProjects"]?.array ?? []).compactMap(\.string),
    codexHome: value["codexHome"]?.string ?? "")
}

private let dataDirCases = VectorCase.list("gui-history", "dataDirs") { v, i in "\(i): \(v["home"]?.string ?? "")" }
private let transcriptPathCases = VectorCase.list("gui-history", "transcriptPath") { v, i in "\(i)" }
private let piFolderCases = VectorCase.list("gui-history", "piSessionFolder") { v, i in
  "\(i): \(v["cwd"]?.string ?? "")"
}

@Suite struct GuiHistoryPathsTests {
  @Test(arguments: dataDirCases) func dataDirs(_ c: VectorCase) {
    let home = c.value["home"]!.string!
    #expect(GuiHistoryPaths.defaultAgentDataDirs(env: env(c.value["env"]), home: home) == dirs(c.value["out"]!))
    #expect(GuiHistoryPaths.piSessionsDir(env: env(c.value["env"]), home: home) == c.value["piSessionsDir"]!.string!)
  }

  @Test(arguments: transcriptPathCases) func transcriptPath(_ c: VectorCase) {
    let out = GuiHistoryPaths.claudeTranscriptPath(c.value["raw"]?.string, dirs: dirs(c.value["dirs"]!))
    #expect(out.map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: piFolderCases) func piSessionFolder(_ c: VectorCase) {
    #expect(GuiHistoryPaths.piSessionFolder(c.value["cwd"]!.string!) == c.value["out"]!.string!)
  }

  @Test func normalizeAndJoin() {
    #expect(PosixPath.normalize("//a") == "/a")
    #expect(PosixPath.normalize("/a//b/../c/.") == "/a/c")
    #expect(PosixPath.normalize("/a/b/") == "/a/b/")
    #expect(PosixPath.normalize("/a/b/../../..") == "/")
    #expect(PosixPath.normalize("a/../..") == "..")
    #expect(PosixPath.normalize("./") == "./")
    #expect(PosixPath.join("/x/..", "p") == "/p")
    #expect(PosixPath.join("", "") == ".")
  }
}
