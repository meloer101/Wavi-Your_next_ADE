// Where the native app's git commands knowingly differ from the TS scenarios the replays compare them with (the
// Electron app is frozen, PRD §6.21; ROADMAP N6 G1): the vectors stay as the TS wrote them, and the replays apply this
// to what they expect and what they got. Anything else still has to match exactly.
enum NativeDivergence {
  /// The new worktree's fetch with the user's fetch config pinned (`PinnedGit.fetch`).
  static let pinnedFetch: [(ts: String, native: String)] = [
    (
      "\u{1F}fetch\u{1F}--all\u{1F}--prune\u{1F}--quiet\u{1E}",
      "\u{1F}fetch\u{1F}--no-prune\u{1F}--no-prune-tags\u{1F}--no-recurse-submodules\u{1F}--no-tags\u{1F}--all"
        + "\u{1F}--prune\u{1F}--quiet\u{1E}"
    )
  ]

  /// The expected records as the native app runs them.
  static func expected(_ records: [String]) -> [String] {
    records.map { record in
      pinnedFetch.reduce(record) { $0.replacingOccurrences(of: $1.ts, with: $1.native) }
    }
  }

  /// Whether a record is a read-only lookup of where a base lives on its remote (`git remote`, `git config --get
  /// branch.<name>.remote` / `.merge`): the native app reads it in more places (compare refs, a PR's base, the git
  /// graph's 已提交), so a base that tracks a branch of another name or lives on another remote than the branch is read
  /// right.
  static func isBaseLookup(_ record: String) -> Bool {
    let argv = record.split(separator: "\u{1E}", maxSplits: 1, omittingEmptySubsequences: false)[0]
      .split(separator: "\u{1F}", omittingEmptySubsequences: false).dropFirst().map(String.init)
    if argv == ["remote"] { return true }
    guard argv.count == 3, argv[0] == "config", argv[1] == "--get", argv[2].hasPrefix("branch.") else { return false }
    return argv[2].hasSuffix(".remote") || argv[2].hasSuffix(".merge")
  }

  /// `got` without the base lookups the expected records do not account for (multiset: an expected copy of a lookup
  /// keeps one).
  static func got(_ got: [String], expected: [String]) -> [String] {
    var left = expected
    return got.filter { record in
      if let i = left.firstIndex(of: record) {
        left.remove(at: i)
        return true
      }
      return !isBaseLookup(record)
    }
  }
}
