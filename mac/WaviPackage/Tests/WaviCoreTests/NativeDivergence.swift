// Where the native app's git commands knowingly differ from the TS scenarios the replays compare them with (the
// Electron app is frozen, PRD §6.21; ROADMAP N6 G1): the vectors stay as the TS wrote them, and the replays apply this
// to what they expect and what they got. Anything else still has to match exactly.
import WaviKit

enum NativeDivergence {
  /// The new worktree's fetch with the user's fetch config pinned (`PinnedGit.fetch`).
  static let pinnedFetch: [(ts: String, native: String)] = [
    (
      "\u{1F}fetch\u{1F}--all\u{1F}--prune\u{1F}--quiet\u{1E}",
      "\u{1F}fetch\u{1F}--no-prune\u{1F}--no-prune-tags\u{1F}--no-recurse-submodules\u{1F}--no-tags\u{1F}--all"
        + "\u{1F}--prune\u{1F}--quiet\u{1E}"
    )
  ]

  /// A new worktree's checkout with a worker per core (`NewSession.parallelCheckout`, PRD v1.346): its `worktree add`
  /// (on a new branch, or a snapshot's detached in `.tr/worktrees`); the archive's and the sync's are as the TS has them.
  static let parallelCheckout: [(ts: String, native: String)] = [
    (
      "\u{1F}worktree\u{1F}add\u{1F}--no-track\u{1F}",
      "\u{1F}-c\u{1F}checkout.workers=0\u{1F}worktree\u{1F}add\u{1F}--no-track\u{1F}"
    ),
    (
      "\u{1F}worktree\u{1F}add\u{1F}--detach\u{1F}<root>/home/.tr/worktrees/",
      "\u{1F}-c\u{1F}checkout.workers=0\u{1F}worktree\u{1F}add\u{1F}--detach\u{1F}<root>/home/.tr/worktrees/"
    ),
  ]

  /// The expected records as the native app runs them, without the base lookups (`isBaseLookup`), in the replays'
  /// order.
  static func expected(_ records: [String]) -> [String] {
    records.filter { !isBaseLookup($0) }.map { record in
      (pinnedFetch + parallelCheckout).reduce(record) { $0.replacingOccurrences(of: $1.ts, with: $1.native) }
    }
    .sorted { $0.jsPrecedes($1) }
  }

  /// Whether a record is a read-only lookup of the remotes and the branches' upstreams (`git remote`, `git config
  /// --get branch.<name>.remote` / `.merge`, `git config --get-regexp`): the native app reads where a base lives on
  /// its remote in one `git config --get-regexp` (`GitRemote.remoteConfig`) where the TS asks three times, and in more
  /// places (compare refs, a PR's base, the git graph's 已提交), so a base that tracks a branch of another name or
  /// lives on another remote than the branch is read right. Left out on both sides.
  static func isBaseLookup(_ record: String) -> Bool {
    let argv = record.split(separator: "\u{1E}", maxSplits: 1, omittingEmptySubsequences: false)[0]
      .split(separator: "\u{1F}", omittingEmptySubsequences: false).dropFirst().map(String.init)
    if argv == ["remote"] { return true }
    if argv.count == 3, argv[0] == "config", argv[1] == "--get-regexp" { return true }
    guard argv.count == 3, argv[0] == "config", argv[1] == "--get", argv[2].hasPrefix("branch.") else { return false }
    return argv[2].hasSuffix(".remote") || argv[2].hasSuffix(".merge")
  }

  /// `got` without the base lookups.
  static func got(_ records: [String]) -> [String] { records.filter { !isBaseLookup($0) } }
}
