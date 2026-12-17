// Replays the pure halves of the main process's git and file modules: Vectors/worktree-files-main.json,
// git-base-main.json, git-merge-main.json and git-graph-main.json (src/main/*.vectors.test.ts,
// src/main/git/base.vectors.test.ts). The git halves are replayed by WaviCoreTests/GitScenarioTests.swift.
import Testing

@testable import WaviKit

private let files = Vectors.load("worktree-files-main", as: JSONValue.self).expandingRuns
private let base = Vectors.load("git-base-main", as: JSONValue.self)
private let merge = Vectors.load("git-merge-main", as: JSONValue.self)
private let graph = Vectors.load("git-graph-main", as: JSONValue.self)

private func strings(_ value: JSONValue?) -> [String] { value?.array?.compactMap(\.string) ?? [] }

@Test func worktreePathRulesMatchTheTS() {
  for item in files["normalizeRelative"]?.array ?? [] {
    let path = item["path"]?.string ?? ""
    #expect(WorktreeFiles.normalizeRelative(path) == item["out"]?.string, "\(path.prefix(40))")
  }
  for item in files["isInside"]?.array ?? [] {
    let (root, target) = (item["root"]?.string ?? "", item["target"]?.string ?? "")
    #expect(WorktreeFiles.isInside(root, target) == item["out"]?.bool, "\(root) \(target)")
  }
  for item in files["classifyChange"]?.array ?? [] {
    let file = item["file"]?.string ?? ""
    let out = WorktreeFiles.classifyChange(file)
    let expected = item["out"]?.object.map {
      ChangeClass(dir: $0["dir"]?.string ?? "", git: $0["git"]?.bool ?? false, code: $0["code"]?.bool ?? false)
    }
    #expect(out == expected, "\(file)")
    #expect(WorktreeFiles.inGeneratedFolder(file) == item["generated"]?.bool, "\(file)")
  }
  for item in files["protectedInside"]?.array ?? [] {
    let guarded = WorktreeFiles.protectedInside(item["root"]?.string ?? "", folders: strings(item["folders"]))
    #expect(guarded == strings(item["out"]), "\(item["root"]?.string ?? "")")
    #expect(WorktreeFiles.watchesRecursively(guarded: guarded) == item["recursive"]?.bool)
  }
  for item in files["isGuarded"]?.array ?? [] {
    let path = item["path"]?.string ?? ""
    #expect(WorktreeFiles.isGuarded(path, strings(item["guarded"])) == item["out"]?.bool, "\(path)")
  }
}

@Test func previewMatchesTheTS() {
  #expect(Int(files["maxPreviewBytes"]?.number ?? 0) == WorktreeFiles.maxPreviewBytes)
  for item in files["preview"]?.array ?? [] {
    let bytes =
      item["utf8"]?.string.map { Array($0.utf8) } ?? (item["bytes"]?.array ?? []).map { UInt8($0.number ?? 0) }
    let preview = bytes.count > WorktreeFiles.maxPreviewBytes ? .tooLarge : WorktreeFiles.preview(bytes)
    let out = item["out"]
    #expect(preview.kind == out?["kind"]?.string, "\(item["name"]?.string ?? "")")
    if case .text(let text) = preview { #expect(text == out?["text"]?.string, "\(item["name"]?.string ?? "")") }
  }
}

@Test func nodePathMatchesTheTS() {
  let path = files["path"]
  for item in path?["normalize"]?.array ?? [] {
    #expect(NodePath.normalize(item["path"]?.string ?? "") == item["out"]?.string, "\(item["path"]?.string ?? "")")
  }
  for item in path?["join"]?.array ?? [] {
    #expect(NodePath.join(strings(item["parts"])) == item["out"]?.string, "\(strings(item["parts"]))")
  }
  for item in path?["resolve"]?.array ?? [] {
    #expect(NodePath.resolve(strings(item["parts"]), cwd: "/cwd/x") == item["out"]?.string, "\(strings(item["parts"]))")
  }
  for item in path?["relative"]?.array ?? [] {
    let (from, to) = (item["from"]?.string ?? "", item["to"]?.string ?? "")
    #expect(NodePath.relative(from, to, cwd: "/cwd/x") == item["out"]?.string, "\(from) \(to)")
  }
  for item in path?["dirname"]?.array ?? [] {
    let p = item["path"]?.string ?? ""
    #expect(NodePath.dirname(p) == item["out"]?.string, "\(p)")
    #expect(NodePath.isAbsolute(p) == item["absolute"]?.bool, "\(p)")
  }
}

@Test(arguments: [Lang.zh, .en]) func gitTextsMatchTheTS(lang: Lang) {
  let key = lang == .zh ? "zh" : "en"
  let texts = base["texts"]?[key]
  let args = base["textArgs"]
  func a(_ name: String, _ i: Int) -> String { args?[name]?.array?[i].string ?? "" }
  #expect(
    GitBaseRules.diverged(base: a("diverged", 0), name: a("diverged", 1), lang: lang) == texts?["diverged"]?.string)
  let operation = GitOperation(rawValue: a("busy", 1)) ?? .merge
  #expect(
    GitBaseRules.busy(base: a("busy", 0), busy: operation, name: a("busy", 2), lang: lang) == texts?["busy"]?.string)
  #expect(GitBaseRules.cannot(base: a("cannot", 0), why: a("cannot", 1), lang: lang) == texts?["cannot"]?.string)
  #expect(GitBaseRules.moved(base: a("moved", 0), lang: lang) == texts?["moved"]?.string)
  #expect(
    GitBaseRules.statusFailed(base: a("statusFailed", 0), why: a("statusFailed", 1), lang: lang)
      == texts?["statusFailed"]?.string)
  #expect(GitBaseRules.dirty(base: a("dirty", 0), name: a("dirty", 1), lang: lang) == texts?["dirty"]?.string)
  #expect(GitBaseRules.busyBase(base: a("busyBase", 0), lang: lang) == texts?["busyBase"]?.string)
  let renamed = strings(merge["textArgs"])
  #expect(
    GitMerge.renamedUpstreamText(base: renamed[0], renamed: renamed[1], lang: lang) == merge["texts"]?[key]?.string)
  #expect(GitGraph.notRepo(lang) == graph["texts"]?[key]?.string)
}

@Test func baseRulesMatchTheTS() {
  let listing = GitWorktrees.parseWorktreePorcelain(base["porcelain"]?.string ?? "")
  for item in base["checkoutIn"]?.array ?? [] {
    let branch = item["branch"]?.string ?? ""
    #expect(GitBaseRules.checkoutIn(listing, branch: branch)?.path == item["out"]?.string, "\(branch)")
  }
  let fetch = base["fetch"]?.array ?? []
  #expect(fetch.count == 2)
  let fetched = [
    GitBaseRules.fetchArgs(remote: "origin", remoteRef: "refs/heads/main", tracking: "refs/remotes/origin/main"),
    GitBaseRules.fetchArgs(
      remote: "up stream", remoteRef: "refs/heads/release/1.0", tracking: "refs/remotes/up stream/release/1.0"),
  ]
  for (item, args) in zip(fetch, fetched) {
    #expect(args == strings(item["args"]))
    #expect(GitBaseRules.fetchTimeoutMs == Int(item["timeout"]?.number ?? 0))
  }
  for item in merge["isOldGit"]?.array ?? [] {
    let message = item["message"]?.string ?? ""
    #expect(GitMerge.isOldGit(message) == item["out"]?.bool, "\(message)")
  }
}

/// remote.ts's choices from the remotes and the upstream config (the git calls are GitRemote's, in WaviCore).
@Test func remoteChoicesMatchTheTS() {
  for item in base["remotes"]?.array ?? [] {
    let name = item["name"]?.string ?? ""
    let remotes = GitBaseRules.remotes(item["remotes"]?.string ?? "")
    #expect(remotes == strings(item["remotesOf"]), "\(name)")
    let upstreams = item["upstreams"]?.object ?? [:]
    func up(_ branch: String?) -> BranchUpstream {
      let entry = branch.flatMap { upstreams[$0] }
      return BranchUpstream(remote: entry?["remote"]?.string ?? "", remoteRef: entry?["merge"]?.string ?? "")
    }
    let branch = item["branch"]?.string
    let baseName = item["base"]?.string ?? ""
    let own = up(branch).remote
    let baseOwn = up(baseName).remote
    #expect(
      GitBaseRules.remoteFor(remotes: remotes, own: own, baseOwn: baseOwn) == item["remoteFor"]?.string, "\(name)")
    #expect(GitBaseRules.remoteFor(remotes: remotes, own: own, baseOwn: "") == item["remoteForBranchOnly"]?.string)
    #expect(
      GitBaseRules.renamedUpstream(up(baseName), base: baseName, remote: "origin") == item["renamedUpstream"]?.string,
      "\(name)")
  }
}

/// The base on its remote (no TS counterpart: ROADMAP N6 G1): the branch its upstream names there, else its own name.
@Test func baseOnRemoteNamesTheBranchThere() {
  let renamed = GitBaseRules.baseOnRemote(
    BranchUpstream(remote: "origin", remoteRef: "refs/heads/master"), base: "main", remote: "origin")
  #expect(renamed == BaseOnRemote(remote: "origin", branch: "master"))
  #expect(renamed.tracking == "refs/remotes/origin/master")
  #expect(renamed.remoteRef == "refs/heads/master")
  #expect(renamed.name == "origin/master")
  // An upstream on another remote, none, or not a branch: the base's own name on the remote picked.
  for up in [
    BranchUpstream(remote: "fork", remoteRef: "refs/heads/master"), BranchUpstream(remote: "", remoteRef: ""),
    BranchUpstream(remote: "origin", remoteRef: "refs/heads/"), BranchUpstream(remote: "origin", remoteRef: "HEAD"),
  ] {
    #expect(
      GitBaseRules.baseOnRemote(up, base: "main", remote: "origin") == BaseOnRemote(remote: "origin", branch: "main"))
  }
  #expect(
    GitBaseRules.baseOnRemote(
      BranchUpstream(remote: "origin", remoteRef: "refs/heads/release/1"), base: "rel", remote: "origin"
    ).tracking
      == "refs/remotes/origin/release/1")
}

/// A pushed branch is fetched into its remote-tracking ref also when git keeps none (single-branch clone).
@Test func aPushedBranchIsFetchedIntoItsTrackingRef() {
  #expect(ShipRules.pushedTracking(remote: "origin", remoteRef: "refs/heads/feat/x") == "refs/remotes/origin/feat/x")
  #expect(
    ShipRules.pushedRefspec(remoteRef: "refs/heads/feat", remote: "fork") == "+refs/heads/feat:refs/remotes/fork/feat")
}

/// What 已提交 asks git about: the counterpart on the base's remote, unless it is missing, the same commit, or the
/// branch checked out is that remote branch itself.
@Test func remoteAheadCandidateIsTheBaseOnItsRemote() {
  let counterpart = "refs/remotes/origin/master"
  #expect(
    GitGraph.remoteAheadCandidate(counterpart: counterpart, branch: "feat", local: "a1", remote: "b2") == counterpart)
  #expect(GitGraph.remoteAheadCandidate(counterpart: counterpart, branch: "feat", local: "a1", remote: "a1") == nil)
  #expect(GitGraph.remoteAheadCandidate(counterpart: counterpart, branch: "feat", local: nil, remote: "b2") == nil)
  #expect(GitGraph.remoteAheadCandidate(counterpart: counterpart, branch: "feat", local: "a1", remote: "") == nil)
  #expect(
    GitGraph.remoteAheadCandidate(counterpart: counterpart, branch: "origin/master", local: "a1", remote: "b2") == nil)
}

/// One read of the remotes and the upstreams decides where the base lives, as the three reads did.
@Test func baseOnRemoteFromOneConfigRead() {
  let config = GitBaseRules.parseRemoteConfig(
    """
    remote.origin.url git@github.com:acme/widget.git
    remote.origin.fetch +refs/heads/*:refs/remotes/origin/*
    remote.Fork.url git@github.com:me/widget.git
    branch.main.remote origin
    branch.main.merge refs/heads/master
    branch.release.1.0.remote Fork
    branch.release.1.0.merge refs/heads/release/1.0
    """)
  #expect(config.remotes == ["origin", "Fork"])
  #expect(config.upstream("release.1.0") == BranchUpstream(remote: "Fork", remoteRef: "refs/heads/release/1.0"))
  #expect(config.upstream("none") == BranchUpstream(remote: "", remoteRef: ""))
  #expect(
    GitBaseRules.baseOnRemote(config, branch: nil, base: "main") == BaseOnRemote(remote: "origin", branch: "master"))
  // No upstream of its own: origin, under its own name.
  #expect(GitBaseRules.baseOnRemote(config, branch: "x", base: "dev") == BaseOnRemote(remote: "origin", branch: "dev"))
  // Several remotes, none origin or the base's: the branch's own.
  let noOrigin = GitBaseRules.parseRemoteConfig(
    "remote.a.url u\nremote.b.url u\nbranch.feat.remote b\nbranch.feat.merge refs/heads/feat\n")
  #expect(GitBaseRules.baseOnRemote(noOrigin, branch: nil, base: "main") == nil)
  #expect(
    GitBaseRules.baseOnRemote(noOrigin, branch: "feat", base: "main") == BaseOnRemote(remote: "b", branch: "main"))
  #expect(GitBaseRules.parseRemoteConfig("") == RemoteConfig(remotes: [], upstreams: [:]))
}
