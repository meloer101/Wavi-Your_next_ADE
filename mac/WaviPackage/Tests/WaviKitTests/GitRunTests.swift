// Replays Vectors/git-run.json (src/main/git/run.vectors.test.ts): the pure half of the git runner.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("git-run", as: JSONValue.self)

private func strings(_ value: JSONValue?) -> [String: String] {
  (value?.object ?? [:]).compactMapValues(\.string)
}

@Test func lastLinesMatchesTheTS() {
  for case let item in vectors["lastLines"]?.array ?? [] {
    let text = item["text"]?.string ?? ""
    let lines = item["lines"]?.number.map { Int($0) } ?? 3
    let max = item["max"]?.number.map { Int($0) } ?? 500
    #expect(GitRun.lastLines(text, lines: lines, max: max) == item["out"]?.string, "\(text)")
  }
}

@Test func appPathAndGitEnvMatchTheTS() {
  for item in vectors["appPath"]?.array ?? [] {
    #expect(GitRun.appPath(strings(item["env"])) == item["out"]?.string, "\(item["name"]?.string ?? "")")
  }
  for item in vectors["gitEnv"]?.array ?? [] {
    let env = GitRun.gitEnv(base: strings(item["env"]), extra: strings(item["extra"]))
    #expect(env == strings(item["out"]), "\(item["name"]?.string ?? "")")
  }
}

@Test func sshCommandMatchesTheTS() {
  for item in vectors["sshCommand"]?.array ?? [] {
    let out = GitRun.sshCommand(environment: strings(item["env"]), coreSshCommand: item["core"]?.string ?? "")
    #expect(out == item["out"]?.string, "\(item["name"]?.string ?? "")")
  }
}

@Test func pinnedArgumentsMatchTheTS() {
  for item in vectors["pinned"]?.array ?? [] {
    let args = item["args"]?.array?.compactMap(\.string) ?? []
    #expect(PinnedGit.merge(args) == item["merge"]?.array?.compactMap(\.string))
    #expect(PinnedGit.rebase(args) == item["rebase"]?.array?.compactMap(\.string))
    #expect(PinnedGit.fetch(args) == item["fetch"]?.array?.compactMap(\.string))
    #expect(PinnedGit.push(args) == item["push"]?.array?.compactMap(\.string))
  }
}

@Test(arguments: [Lang.zh, .en]) func stopTextsMatchTheTS(lang: Lang) {
  let texts = vectors["stopped"]?[lang == .zh ? "zh" : "en"]
  #expect("\n" + GitRun.timedOut(seconds: 1, lang: lang) == texts?["timedOut"]?.string)
  #expect("\n" + GitRun.tooMuchOutput(mib: 2, lang: lang) == texts?["tooMuchOutput"]?.string)
}

@Test func aLongStderrKeepsItsWholeFirstLines() {
  let lines = String(repeating: "0123456789\n", count: 300)
  let head = GitRun.stderrHead(lines)
  #expect(head.utf16.count <= maxStderrHeadUnits)
  #expect(head.hasSuffix("\n"))
  #expect(lines.hasPrefix(head))
  #expect(head.utf16.count == (maxStderrHeadUnits / 11) * 11)
  // One line longer than the head: its first units, ended as a line.
  let long = String(repeating: "x", count: maxStderrHeadUnits * 2)
  #expect(GitRun.stderrHead(long) == String(repeating: "x", count: maxStderrHeadUnits) + "\n")
  #expect(GitRun.cutStderr(head: "a\n", tail: "z\n") == "a\n…\nz\n")
}

@Test func theGraphsFetchFollowsTagsAsGitDoes() {
  #expect(
    PinnedGit.fetchFollowingTags("--all", "--quiet")
      == ["fetch", "--no-prune", "--no-prune-tags", "--no-recurse-submodules", "--all", "--quiet"])
  #expect(PinnedGit.fetch("--all").contains("--no-tags"))
}
