// 新建会话 (PRD F4, Figma 15): the port of src/shared/new-session.ts (PRD §6.21) — what main tells the sheet about a
// project, the request that creates a worktree, and the pure rules both sides share: generated branch names, folder
// names, the branch list, the remembered working-directory and 界面 choices and payload validation — plus the pure
// parts of src/main/worktree-create.ts (where worktrees go, which `.worktreeinclude` matches are copied, which remote
// a PR head's branch tracks). Vectors: Tests/WaviKitTests/Vectors/new-session.json; `slugify`'s are in
// github-board.json.
import Foundation

public struct NewSessionBranch: Hashable, Sendable {
  /// Short name: `main`, or `origin/feat/x` for a remote branch.
  public var name: String
  public var remote: Bool
  /// Folder of the worktree that has this local branch checked out; nil when no worktree has it.
  public var worktreePath: String?
  /// That worktree is the project's main checkout.
  public var inMainCheckout: Bool

  public init(name: String, remote: Bool, worktreePath: String?, inMainCheckout: Bool) {
    self.name = name
    self.remote = remote
    self.worktreePath = worktreePath
    self.inMainCheckout = inMainCheckout
  }
}

public struct NewSessionInfo: Hashable, Sendable {
  /// False when the project folder is not in a git repository: only 当前目录 is possible.
  public var repo: Bool
  /// What the main checkout has out; nil when detached or not a repo.
  public var currentBranch: String?
  /// The branch new worktrees start from by default (origin's default, else main / master, else current).
  public var defaultBranch: String?
  public var branches: [NewSessionBranch]
  /// `<prefix>/` of generated branch names, from git's user.name or the login name; '' for none.
  public var prefix: String
  /// Absolute folder new worktrees of this repository go in (`~/.tr/worktrees/<repo>`).
  public var worktreesDir: String
  /// Names already used inside worktreesDir.
  public var takenFolders: [String]
  /// Ignored files `.worktreeinclude` asks to copy (relative, at most `NewSession.maxIncludeListed`).
  public var includeFiles: [String]
  /// All of them; 0 when there is no `.worktreeinclude`.
  public var includeCount: Int
  /// `.tr/settings.toml` of the main checkout has a setup script (PRD F4); 准备 then also runs it.
  public var hasSetup: Bool

  public init(
    repo: Bool, currentBranch: String?, defaultBranch: String?, branches: [NewSessionBranch], prefix: String,
    worktreesDir: String, takenFolders: [String], includeFiles: [String], includeCount: Int, hasSetup: Bool
  ) {
    self.repo = repo
    self.currentBranch = currentBranch
    self.defaultBranch = defaultBranch
    self.branches = branches
    self.prefix = prefix
    self.worktreesDir = worktreesDir
    self.takenFolders = takenFolders
    self.includeFiles = includeFiles
    self.includeCount = includeCount
    self.hasSetup = hasSetup
  }

  /// A folder that is not in a git repository.
  public static let none = NewSessionInfo(
    repo: false, currentBranch: nil, defaultBranch: nil, branches: [], prefix: "", worktreesDir: "", takenFolders: [],
    includeFiles: [], includeCount: 0, hasSetup: false)
}

public enum WorktreeCreateRefusal: String, Hashable, Sendable {
  /// the payload did not validate
  case invalid
  case notARepo = "not-a-repo"
  case branchExists = "branch-exists"
  case folderExists = "folder-exists"
  case baseMissing = "base-missing"
  /// `git worktree add` failed for another reason (message has git's words)
  case git
}

public enum WorktreeCreateResult: Hashable, Sendable {
  /// `notes`: what went wrong without stopping the worktree (empty when nothing did).
  case created(path: String, notes: [WorktreeCreateNote])
  case refused(reason: WorktreeCreateRefusal, message: String?)
}

/// Something creating a worktree could not do that still left it usable.
public enum WorktreeCreateNote: Hashable, Sendable {
  /// The fetch before branching failed (offline, a login git cannot ask for): the branch started from the local refs.
  case fetchFailed(GitFailure)
  /// `branch.<name>.base` was not written (what git printed): the Worktree view and the merge fall back on the main
  /// branch.
  case baseNotSaved(String)
}

public enum BranchNameProblem: String, Hashable, Sendable {
  case empty, invalid, exists
}

/// 本地分支 / 远程分支 of the 基于 menu (Figma 15C).
public struct BranchGroups: Hashable, Sendable {
  public var local: [NewSessionBranch]
  public var remote: [NewSessionBranch]
}

public enum NewSession {
  public static let maxIncludeListed = 20
  static let maxPath = 4096
  /// worktree-create.ts: `.worktreeinclude` matches copied at most (a pattern that catches node_modules collapses to one
  /// folder entry).
  public static let maxInclude = 1000
  /// worktree-create.ts's timeouts and stdout limit.
  public static let gitTimeoutMs = 15_000
  /// `worktree add` checks out the whole tree.
  public static let addTimeoutMs = 5 * 60_000
  public static let fetchTimeoutMs = 30_000
  /// `worktree add` checks the files out with a worker per core (git's default is one): about 1 s in place of 3–4 s
  /// for a 2800-file tree.
  public static let parallelCheckout = ["-c", "checkout.workers=0"]
  public static let maxBuffer = 32 * 1024 * 1024

  // MARK: - names

  /// Lowercase ASCII words joined by `-`; accents dropped, anything else removed: NFKD, the combining marks U+0300–036F
  /// out, lower case, every run of anything but `a-z0-9` one `-`, none at either end.
  public static func slugify(_ text: String) -> String {
    let lowered = text.decomposedStringWithCompatibilityMapping.utf16.filter { !(0x0300...0x036F).contains($0) }
    var out: [UInt16] = []
    var dash = false
    for unit in JSText.string(lowered).lowercased().utf16 {
      if JSCheck.isLowerOrDigit(unit) {
        if dash && !out.isEmpty { out.append(0x2D) }
        out.append(unit)
        dash = false
      } else {
        dash = true
      }
    }
    return JSText.string(out)
  }

  /// `<prefix>` of generated branch names: the first word of git's user.name, else the login name; '' when neither is
  /// usable (a slug of 2–24 letters).
  public static func branchPrefix(_ gitUserName: String, _ loginName: String) -> String {
    for source in [gitUserName, loginName] {
      let units = Array(source.jsTrimmed.utf16)
      let firstWord = units.prefix { !JSText.isWhitespace($0) }
      let first = slugify(JSText.string(firstWord))
      if first.utf16.count >= 2 && first.utf16.count <= 24 { return first }
    }
    return ""
  }

  public static let adjectives = [
    "amber", "bold", "brave", "brisk", "calm", "clever", "cosmic", "crisp", "dapper", "eager",
    "fancy", "gentle", "glad", "golden", "happy", "jolly", "keen", "lively", "lucky", "mellow",
    "misty", "nimble", "noble", "plucky", "polite", "quick", "quiet", "rapid", "rosy", "shiny",
    "silver", "sleek", "snowy", "sunny", "swift", "tidy", "vivid", "warm", "witty", "zesty",
  ]

  public static let nouns = [
    "badger", "beacon", "bison", "cedar", "comet", "coral", "crane", "dune", "falcon", "fern",
    "finch", "fjord", "gecko", "heron", "ibis", "koala", "lark", "lemur", "lynx", "maple",
    "meadow", "otter", "owl", "panda", "pebble", "puffin", "quail", "raven", "reef", "river",
    "robin", "sparrow", "spruce", "stork", "tiger", "tulip", "walrus", "willow", "wren", "yak",
  ]

  /// `items[Math.floor(random() * items.length) % items.length]`.
  static func pick(_ items: [String], _ random: () -> Double) -> String {
    let index = Int((random() * Double(items.count)).rounded(.down)) % items.count
    return items[index < 0 ? index + items.count : index]
  }

  /// `<prefix>/<adjective>-<noun>` (no prefix: just the two words) that is not in `taken`. After 20 unlucky draws a
  /// number is added, so this always returns. `random` gives numbers in [0, 1), as Math.random does.
  public static func generateBranchName(
    prefix: String, taken: Set<String>, random: () -> Double = { Double.random(in: 0..<1) }
  ) -> String {
    func make(_ suffix: String) -> String {
      let words = "\(pick(adjectives, random))-\(pick(nouns, random))\(suffix)"
      return prefix.isEmpty ? words : "\(prefix)/\(words)"
    }
    for _ in 0..<20 {
      let name = make("")
      if !taken.contains(name) { return name }
    }
    var n = 2
    while true {
      let name = make("-\(n)")
      if !taken.contains(name) { return name }
      n += 1
    }
  }

  static func isFolderUnit(_ u: UInt16) -> Bool { JSCheck.isAlnum(u) || u == 0x2E || u == 0x5F || u == 0x2D }

  /// A folder name is one plain path segment: 1–100 of `A-Za-z0-9._-`, not only dots.
  public static func isSafeFolderName(_ name: String) -> Bool { WorktreeCreateRequest.isSafeFolderName(name) }

  /// Folder for a branch: its last segment (`jacob/swift-otter` → `swift-otter`), made unique among `taken`.
  public static func folderNameFor(_ branch: String, taken: Set<String>) -> String {
    let last = branch.jsSplit("/").last { !$0.isEmpty } ?? ""
    // Each run of other units one `-`, then `-` and `.` off both ends, then at most 80.
    var out: [UInt16] = []
    var inRun = false
    for unit in last.utf16 {
      if isFolderUnit(unit) {
        out.append(unit)
        inRun = false
      } else if !inRun {
        out.append(0x2D)
        inRun = true
      }
    }
    let edge: (UInt16) -> Bool = { $0 == 0x2D || $0 == 0x2E }
    let start = out.firstIndex { !edge($0) } ?? out.count
    let end = out.lastIndex { !edge($0) }.map { $0 + 1 } ?? start
    let trimmed = start < end ? Array(out[start..<end].prefix(80)) : []
    let base = trimmed.isEmpty ? "worktree" : JSText.string(trimmed)
    if !taken.contains(base) { return base }
    var n = 2
    while taken.contains("\(base)-\(n)") { n += 1 }
    return "\(base)-\(n)"
  }

  /// Why a typed branch name cannot be created, or nil. Only local branches clash (`origin/x` may share the name).
  public static func branchNameProblem(_ name: String, branches: [NewSessionBranch]) -> BranchNameProblem? {
    if name.jsTrimmed.isEmpty { return .empty }
    if !GitLog.isValidRefName(name) || name.jsStarts(with: "refs/") || name == "HEAD" { return .invalid }
    return branches.contains { !$0.remote && $0.name.jsEquals(name) } ? .exists : nil
  }

  // MARK: - the branch list (Figma 15C)

  /// JavaScript's stable `sort` with a comparator returning a negative number for "a first".
  static func stableSorted<T>(_ items: [T], _ compare: (T, T) -> Int) -> [T] {
    items.enumerated().sorted { a, b in
      let c = compare(a.element, b.element)
      return c != 0 ? c < 0 : a.offset < b.offset
    }.map(\.element)
  }

  static func byName(_ a: NewSessionBranch, _ b: NewSessionBranch) -> Int {
    a.name.jsPrecedes(b.name) ? -1 : b.name.jsPrecedes(a.name) ? 1 : 0
  }

  /// 本地分支 / 远程分支 for the 基于 menu, filtered by `query` (case-insensitive substring). Local: the default branch
  /// first, then by name. Remote: `*/HEAD` and branches that also exist locally under the same name are left out.
  public static func groupBranches(_ branches: [NewSessionBranch], defaultBranch: String?, query: String = "")
    -> BranchGroups
  {
    let needle = query.jsTrimmed.lowercased()
    func matches(_ b: NewSessionBranch) -> Bool { needle.isEmpty || b.name.lowercased().jsIncludes(needle) }
    let localNames = Set(branches.filter { !$0.remote }.map(\.name.jsKey))
    let local = stableSorted(branches.filter { !$0.remote && matches($0) }) { a, b in
      if let d = defaultBranch, a.name.jsEquals(d) { return -1 }
      if let d = defaultBranch, b.name.jsEquals(d) { return 1 }
      return byName(a, b)
    }
    let remote = stableSorted(
      branches.filter { b in
        guard b.remote, matches(b) else { return false }
        let short = b.name.jsIndex(of: "/").map { b.name.jsDropFirst($0 + 1) } ?? b.name
        return short != "HEAD" && !localNames.contains(short.jsKey)
      }, byName)
    return BranchGroups(local: local, remote: remote)
  }

  /// The branch 基于 starts on: the default branch, else the current one, else the first local branch.
  public static func defaultBase(defaultBranch: String?, currentBranch: String?, branches: [NewSessionBranch])
    -> String?
  {
    defaultBranch ?? currentBranch ?? branches.first { !$0.remote }?.name
  }

  // MARK: - the remembered 工作目录 and 界面

  /// 工作目录 for a project: what was used last time, first time 新 worktree; a folder that is not a repo can only be
  /// 当前目录.
  public static func initialWorkdir(_ remembered: [String: Workdir], projectId: String, repo: Bool) -> Workdir {
    repo ? remembered[projectId] ?? .worktree : .current
  }

  /// Records the choice a session was created with. A forced 当前目录 (not a repo) is not a choice and is not
  /// remembered.
  public static func rememberWorkdir(
    _ remembered: [String: Workdir], projectId: String, choice: Workdir, repo: Bool
  ) -> [String: Workdir] {
    if !repo || remembered[projectId] == choice { return remembered }
    var out = remembered
    out[projectId] = choice
    return out
  }

  /// 界面 for a project: what was used last time; the first time GUI.
  public static func initialUi(_ remembered: [String: SessionUi], projectId: String) -> SessionUi {
    remembered[projectId] ?? .gui
  }

  /// Records the 界面 a session was created with. A CLI forced by the agent (no GUI for it) is not a choice.
  public static func rememberUi(_ remembered: [String: SessionUi], projectId: String, choice: SessionUi, forced: Bool)
    -> [String: SessionUi]
  {
    if forced || remembered[projectId] == choice { return remembered }
    var out = remembered
    out[projectId] = choice
    return out
  }

  // MARK: - validation in main

  /// A `startAt` main accepts: a remote-tracking branch (`refs/remotes/<remote>/<branch>`), or a PR head fetched under
  /// `refs/wavi/pull/<n>`.
  public static func isStartAt(_ value: String) -> Bool { GitRef.isStartAt(value) }

  static func absolutePath(_ value: JSONValue?) -> String? {
    guard let s = value?.string, s.jsStarts(with: "/"), s.utf16.count <= maxPath, !s.utf16.contains(0) else {
      return nil
    }
    return s
  }

  static func refName(_ value: JSONValue?) -> String? {
    guard let s = value?.string, GitLog.isValidRefName(s) else { return nil }
    return s
  }

  /// The create request as main accepts it, or nil. (Whether root is a project, the branch is new, … is checked
  /// against git.) A key present with `null` counts as given, as `!== undefined` reads it.
  public static func parseCreateRequest(_ raw: JSONValue?) -> WorktreeCreateRequest? {
    guard let r = raw?.object, let root = absolutePath(r["root"]), let base = refName(r["base"]),
      let folder = r["folder"]?.string, isSafeFolderName(folder), let prepare = r["prepare"]?.bool
    else { return nil }
    if let snapshotOf = r["snapshotOf"] {
      // A snapshot gets no branch (detached HEAD); whether `snapshotOf` belongs to this repository is checked against
      // git.
      guard let from = absolutePath(snapshotOf), r["branch"] == .string(""), r["startAt"] == nil else { return nil }
      return WorktreeCreateRequest(
        root: root, branch: "", base: base, folder: folder, prepare: prepare, snapshotOf: from)
    }
    guard let branch = refName(r["branch"]), !branch.jsStarts(with: "refs/"), branch != "HEAD" else { return nil }
    if let startAt = r["startAt"] {
      guard let start = startAt.string, isStartAt(start) else { return nil }
      return WorktreeCreateRequest(
        root: root, branch: branch, base: base, folder: folder, prepare: prepare, startAt: start)
    }
    return WorktreeCreateRequest(root: root, branch: branch, base: base, folder: folder, prepare: prepare)
  }

  // MARK: - worktree-create.ts's pure parts

  /// Where new worktrees of a repository go: `~/.tr/worktrees/<repo folder name>` (PRD F4).
  public static func worktreesDirFor(_ top: String, home: String) -> String {
    // `path.basename`: the last segment, trailing slashes ignored.
    NodePath.join([home] + GitWorktrees.waviWorktreesDir + [top.jsSplit("/").last { !$0.isEmpty } ?? ""])
  }

  /// The `.worktreeinclude` matches of `ls-files -z --others --ignored --directory` worth asking check-ignore about:
  /// non-empty, a normalized relative path once a folder's `/` is off, at most `maxInclude`.
  public static func includeCandidates(_ listed: String) -> [String] {
    Array(
      listed.jsSplit("\0").filter { path in
        !path.isEmpty && WorktreeFiles.normalizeRelative(path.jsEnds(with: "/") ? String(path.dropLast()) : path) != nil
      }.prefix(maxInclude))
  }

  /// The candidates `check-ignore -z --stdin` printed, in the candidates' order.
  public static func ignoredCandidates(_ candidates: [String], checkIgnoreOutput: String) -> [String] {
    let ignored = Set(checkIgnoreOutput.jsSplit("\0").filter { !$0.isEmpty }.map(\.jsKey))
    return candidates.filter { ignored.contains($0.jsKey) }
  }

  /// The remote a branch started at `refs/remotes/<tracked>` tracks: the longest remote name that prefixes `tracked`
  /// (a remote may itself contain `/`); nil when none does. `remotesOutput`: `git remote`.
  public static func trackedRemote(_ tracked: String, remotesOutput: String) -> String? {
    let remotes = remotesOutput.jsSplit("\n").map(\.jsTrimmed).filter { !$0.isEmpty }
    let fitting = remotes.filter { tracked.jsStarts(with: "\($0)/") }
    return stableSorted(fitting) { $1.utf16.count - $0.utf16.count }.first
  }
}
